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
    /// 新循环最近一次 turn 的 token 汇总（主界面 usage 行；旧循环为 nil）。
    var tokenUsage: CodexResponsesUsage?
    /// 新循环压缩审计提示（nil = 未发生/未失败）。
    var compactionNote: String?
    /// 进行中通过 steer 追加的用户输入（完成后按序写回历史）。
    var steerTexts: [String] = []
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
    /// 父 spawn_subagent callID → 子代理内部 callID 集合；完成后只合并本轮所属产物。
    fileprivate var subagentCallIDsByParent: [String: Set<String>] = [:]

    var activeApproval: PendingApproval? {
        // 新请求优先：连续审批时旧的 resolving 卡不能盖住待处理的新卡。
        pendingApproval ?? resolvingApproval
    }

    /// 新审批等待开始时清理上一张卡的"处理中"状态（连续审批不卡死）。
    func beginCodexApproval(_ pending: PendingApproval) {
        resolvingApproval = nil
        resolvingDecision = nil
        pendingApproval = pending
    }

    var isResolvingApproval: Bool {
        resolvingApproval != nil
    }

    init(conversationID: UUID) {
        self.conversationID = conversationID
    }
}

/// 解决 researchOperation 闭包在 bridge 初始化前需要回读 activeParentCallID 的引用盒。
@MainActor
private final class CodexResearchBridgeBox {
    weak var bridge: CodexResearchBridge?
}

@MainActor
@Observable
final class AgentRuntime {
    private(set) var runs: [UUID: AgentRunState] = [:]

    private let store: WorkspaceStore
    private let agentStore: AgentStore
    private let runHistory: AgentRunHistoryStore?
    private let workflowStore: WorkflowStore?
    /// 当前用户正在查看/授权的画布；nil 时只允许唯一画布或拒绝多画布选择。
    var activeWorkflowID: UUID?
    private let tools: ResearchToolRegistry
    private var canvasTools: AgentCanvasTools? {
        guard let workflowStore else { return nil }
        return AgentCanvasTools(store: workflowStore, workflowID: activeWorkflowID, ledger: canvasCommitLedger)
    }
    private let canvasCommitLedger: AgentCanvasCommitLedger
    private var compactionDisabledConversations: Set<UUID> = []
    private var lastCompactionAt: Date?
    private var toolLoopGuard = AgentToolLoopGuard()
    /// In-memory only. Grants disappear when the task/run is discarded or the
    /// app restarts; persistent "always" rules live in agentPermissions.
    private var taskPermissionGrants: [AgentTaskPermissionGrant] = []
    private(set) var taskPermissionsPaused = false
    private var activeAuthorizationTaskGrants: [AgentTaskPermissionGrant] {
        taskPermissionsPaused ? [] : taskPermissionGrants
    }
    let browserController = MissionBrowserController()
    let executionStore: ResearchExecutionStore
    private let analysisService: ResearchAnalysisService
    private let literatureClient: LiteratureSearchClient
    private let writeSnapshotStore: AgentWriteSnapshotStore
    /// manual: 每次确认；automatic: 当前项目内固定研究操作自动批准；full 不提供任意 shell 权限。
    var approvalMode = "manual"
    /// Tests may compress the subagent deadline; production uses the default clock.
    var subagentTimeoutScheduler: AgentSubagentRunner.TimeoutScheduler?

    init(store: WorkspaceStore, agentStore: AgentStore, runHistory: AgentRunHistoryStore? = nil, workflowStore: WorkflowStore? = nil, literatureClient: LiteratureSearchClient? = nil) {
        self.store = store
        self.agentStore = agentStore
        self.runHistory = runHistory
        self.workflowStore = workflowStore
        self.canvasCommitLedger = AgentCanvasCommitLedger(store: workflowStore)
        self.literatureClient = literatureClient ?? LiteratureSearchClient()
        tools = ResearchToolRegistry(store: store)
        let executions = ResearchExecutionStore(
            root: store.supportDirectory,
            paths: store.paths,
            writeGate: store.writeGate
        )
        executionStore = executions
        writeSnapshotStore = AgentWriteSnapshotStore(supportDirectory: store.supportDirectory)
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
            let scope = (notification.userInfo?["rememberScope"] as? String)
                .flatMap(AgentApprovalRememberScope.init(rawValue:)) ?? .once
            Task { @MainActor in
                self?.resolveBrowserApproval(
                    id: approvalID, approved: approved,
                    dangerousConfirmed: confirmed, rememberScope: scope
                )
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
        tools.definitions + [WebSearchClient.toolDefinition] + BrowserAgentTools.definitions + AgentCanvasTools.toolDefinitions + [Self.subagentToolDefinition]
    }

    private static let subagentToolDefinition = ModelToolDefinition(
        name: "spawn_subagent",
        description: "仅在用户明确要求委派、或独立可并行且会产生大量探索结果时启动受控子代理。角色：file_explorer/literature_researcher/data_analyst。子代理独立上下文，只回传摘要；写、网络和命令审批仍由主会话处理。",
        parametersJSON: #"{"type":"object","properties":{"role":{"type":"string","enum":["file_explorer","literature_researcher","data_analyst"]},"objective":{"type":"string"},"context_digest":{"type":"string"},"deliverable_format":{"type":"string"},"allowed_paths":{"type":"array","items":{"type":"string"}},"estimated_output_tokens":{"type":"integer"},"independent_parallel_work":{"type":"boolean"},"high_value":{"type":"boolean"}},"required":["role","objective"],"additionalProperties":false}"#
    )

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
    @discardableResult
    func regenerate(
        conversation: AgentConversation,
        context: AgentContext,
        profile: ModelProfile,
        client: (any AgentModelClient)? = nil,
        team: AgentTeam? = nil
    ) -> Bool {
        guard workspaceWritesActive else { return false }
        guard conversation.messages.last?.role == .user else { return false }
        guard state(for: conversation.id)?.isRunning != true else { return false }
        startRun(
            conversation: conversation,
            context: context,
            profile: profile,
            client: client,
            userPrompt: nil,
            team: team
        )
        return state(for: conversation.id)?.isRunning == true
    }

    /// Retry the last user turn after an App exit/interruption. The trimmed
    /// conversation is persisted before restart; no duplicate prompt is sent.
    @discardableResult
    func retryInterruptedTurn(
        conversation: AgentConversation,
        context: AgentContext,
        profile: ModelProfile,
        client: (any AgentModelClient)? = nil
    ) -> Result<Void, InterruptedRetryError> {
        guard workspaceWritesActive else { return .failure(.workspaceInactive) }
        guard state(for: conversation.id)?.isRunning != true else { return .failure(.alreadyRunning) }
        guard agentStore.snapshot.conversations.contains(where: { $0.id == conversation.id }) else {
            return .failure(.conversationNotFound)
        }
        let interruptedRunID = runHistory?.latestInterruptedRun(for: conversation.id)?.id
        var trimmed = conversation
        let removed = InterruptedTurnCleaner.trimIncompleteTail(&trimmed)
        guard trimmed.messages.last?.role == .user else { return .failure(.noUserTurn) }
        agentStore.update(trimmed)
        guard regenerate(
            conversation: trimmed,
            context: context,
            profile: profile,
            client: client
        ) else { return .failure(.startFailed) }
        if let interruptedRunID {
            runHistory?.dismissInterruptedRun(interruptedRunID)
        }
        if removed > 0, let activeState = state(for: trimmed.id) {
            recordEvent(
                AgentRunEvent.Kind.context,
                title: "已清理 \(removed) 条未完成消息并重新执行",
                detail: "保留最后一条用户提问；已完成的外部写入不会回滚。",
                to: activeState
            )
        }
        return .success(())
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
        state.tokenUsage = nil
        state.compactionNote = nil
        state.steerTexts = []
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
        toolLoopGuard.reset()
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
                    // 只有 Anthropic 直连强制要求 Key；OpenAI 兼容本地服务
                    // 与 Aetheris 云端匿名试用都允许空令牌。
                    if key.isEmpty && profile.provider == .anthropic {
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
                } else if shouldUseCodexLoop(profile: profile, client: client) {
                    // FR-11：通用对话默认路由新循环（Codex 架构移植）；
                    // 旧 runLoop 仅在后备通道活跃（useCodexLoop=false、显式注入 client、
                    // 非 Responses provider、团队路径），二者不同时运行。
                    try await runCodexLoopTurn(
                        conversation: &conversation,
                        state: state,
                        context: context,
                        profile: profile,
                        effectivePrompt: effectivePrompt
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
                    recordEvent(AgentRunEvent.Kind.cancelled, title: "任务已取消", detail: runError ?? "", status: "cancelled", to: state)
                } else {
                    recordEvent(AgentRunEvent.Kind.error, title: "任务失败", detail: runError ?? "未知错误", status: "error", to: state)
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
        dangerousConfirmed: Bool = false,
        rememberScope: AgentApprovalRememberScope = .once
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
            if approved {
                rememberApproval(rememberScope, request: permissionRequest)
            }
            recordPermission(
                approved ? .allowWithoutPrompt : .deny("用户拒绝本次操作"),
                request: permissionRequest,
                approvalID: request.id,
                reason: approved ? "用户已批准本次操作（\(rememberScope.title)）" : "用户拒绝本次操作"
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
        revokeTaskPermissions(conversationID: state.conversationID)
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
        // Task grants intentionally survive between turns in the same
        // conversation. Cancel, discard or "pause all" revokes them.
        // tokenUsage/compactionNote 保留到下一轮开始：turn 结束后主界面仍需
        // 展示本轮用量与压缩审计（原实现在 defer 中清空，完成态永远看不到）。
        state.steerTexts = []
        clearApprovalPresentation(state)
    }

    // MARK: - 新循环路由（FR-11 Codex 架构移植）

    /// 测试注入点：新循环 Responses 客户端工厂（nil 时用生产 credentialed session）。
    var codexResponsesSessionFactory: (@MainActor (URL, String) -> CodexResponsesClient)?
    /// rollout 存储注入点；nil 时使用 `<workspace>/.codex-threads`（FR-1 生产落盘）。
    var codexThreadStore: CodexThreadStore?
    /// 活跃的新循环 runner（steer 注入用）；turn 结束即移除。
    private var activeCodexRunners: [UUID: CodexTurnRunner] = [:]
    private var activeCodexResearch: [UUID: CodexResearchBridge] = [:]

    /// 新循环 runner 是否已注册并可接收 steer（run 刚启动的窗口可能尚未注册）。
    func canSteer(conversationID: UUID) -> Bool {
        activeCodexRunners[conversationID] != nil
            && runs[conversationID]?.isRunning == true
    }

    /// 运行中追加指令（steer，不重启轮）。仅当该会话正跑新循环时成功；
    /// 返回 false 时调用方保留草稿，不得清空后调用会被运行态 guard 拒绝的 send。
    @discardableResult
    func steer(conversationID: UUID, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let runner = activeCodexRunners[conversationID],
              let state = runs[conversationID], state.isRunning else { return false }
        runner.steer(trimmed)
        state.steerTexts.append(trimmed)
        if let research = activeCodexResearch[conversationID] {
            research.lastUserText = trimmed
        }
        return true
    }

    /// 仅当权限矩阵显式允许 MCP 时启动 Aetheris 自有只读 MCP 子进程。
    /// 默认规则为 deny，因此默认不产生额外进程；发现失败由 host 降级为其余工具面。
    private func makeCodexMCPBridgeIfAllowed() -> CodexMCPBridge? {
        let effect = AgentPermissionEngine.decision(
            for: AgentPermissionRequest(capability: .mcp, target: "aetheris"),
            settings: store.settings.agentPermissions
        )
        if case .deny = effect { return nil }
        let executable = Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "")
        guard executable.path.contains("/Aetheris") || FileManager.default.isExecutableFile(atPath: executable.path) else {
            return nil
        }
        let client = AgentMCPClient(executableURL: executable, workspaceURL: store.supportDirectory)
        return CodexMCPBridge(client: client, serverName: "aetheris")
    }

    /// 通用对话是否路由到新循环：开关（默认开）、provider 支持 Responses 直连、
    /// 且未显式注入模型客户端（注入 client = 测试/专用旧循环通道）。
    /// 团队路径不经此判断（仍走旧循环）；anthropic/aetherisCloud 中继适配为后续能力。
    private func shouldUseCodexLoop(profile: ModelProfile, client: (any AgentModelClient)?) -> Bool {
        store.settings.useCodexLoop && client == nil && profile.provider == .openAICompatible
    }

    /// 新循环审批桥：复用既有审批 UI 与 resolveApproval（PendingApproval → waitForApproval）。
    private func makeCodexApprovalHandler(
        state: AgentRunState,
        conversationID: UUID
    ) -> CodexToolApprovalHandler {
        { [weak self] request in
            guard let self else { return .cancelled }
            let wire = ModelWireToolCall(id: request.callID, name: request.toolName, argumentsJSON: "{}")
            // 映射工具类别到既有审批卡 kind，并携带完整审阅文本与危险确认，
            // 使主界面审批卡不丢命令/diff（Review P1-5）。
            let kind: ResearchApprovalKind
            switch request.toolName {
            case "exec_command": kind = .command
            case "apply_patch", "write_file", "delete_file", "canvas_propose": kind = .fileWrite
            case "search_literature": kind = .literatureSearch
            case "web_search": kind = .webSearch
            case "analyze_dataset": kind = .datasetAnalysis
            case "chemistry_descriptors": kind = .chemistry
            case "read_file", "list_dir", "glob", "grep": kind = .readFile
            default: kind = .fileWrite
            }
            // 审批等待期间活动项显示"等待批准"，否则一直停在"执行中"（TR-10.2）。
            self.upsertStep(
                state: state,
                call: wire,
                status: .awaitingApproval,
                detail: "等待用户批准"
            )
            // 上一张卡可能仍显示"正在执行/拒绝"；新等待开始时清除，
            // 否则旧 resolving 卡与新 pending 卡冲突（连续审批卡死）。
            var pending = PendingApproval(
                conversationID: conversationID,
                toolCallID: request.callID,
                title: request.title,
                summary: request.summary,
                action: ResearchApprovalAction(kind: kind, inputSummary: request.summary),
                requiresDangerousConfirmation: request.dangerous,
                reviewText: request.reviewText
            )
            pending.isExpanded = true
            state.permissionRequests[request.callID] = request.permissionRequest
            state.beginCodexApproval(pending)
            let decision = await self.waitForApproval(state: state, call: wire, pending: pending)
            if decision == nil {
                self.upsertStep(state: state, call: wire, status: .rejected, detail: "本轮已取消")
            }
            guard let decision else { return .cancelled }
            // 停止按钮/取消本轮走 cancel()：continuation 以 false 恢复，
            // 但此时取消标记已置位，必须映射为中止 turn 而非普通拒绝。
            if !decision, Task.isCancelled || state.isCancellationRequested {
                self.upsertStep(state: state, call: wire, status: .rejected, detail: "本轮已取消")
                return .cancelled
            }
            state.resolvingApproval = nil
            state.resolvingDecision = nil
            self.upsertStep(
                state: state,
                call: wire,
                status: decision ? .running : .rejected,
                detail: decision ? "已批准，执行中" : "用户拒绝执行"
            )
            return decision ? .approved : .denied
        }
    }

    /// 新循环一轮 turn：CodexResponses 直连 + CodexToolHost/CodexResearchBridge；
    /// 事件翻译进 AgentRunState（旧 UI 实时渲染流式/活动项/审批），
    /// 完成或中断后把工具观察与回复写回 conversation（历史回放可见）。
    private func runCodexLoopTurn(
        conversation: inout AgentConversation,
        state: AgentRunState,
        context: AgentContext,
        profile: ModelProfile,
        effectivePrompt: String
    ) async throws {
        // 1) 路由与密钥（对照 startRun 内旧循环的 client 组装）。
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
        if key.isEmpty && profile.provider == .anthropic {
            throw AgentModelError.missingAPIKey
        }
        guard !profile.baseURL.isEmpty, let baseURL = URL(string: profile.baseURL) else {
            throw AgentModelError.invalidConfiguration("模型地址无效：\(profile.baseURL)")
        }
        let responsesClient = codexResponsesSessionFactory?(baseURL, key) ?? CodexResponsesClient(
            baseURL: baseURL,
            apiKey: key,
            timeoutInterval: 120,
            maxRetryCount: 2
        )

        // 2) 初始输入：developer 指令（旧 system prompt）+ AGENTS/环境 + 历史回放 + 新提问。
        // 本轮 assistant 消息（含 toolCalls）在每个模型响应后持久化，保证跨轮配对（P1-4）。
        var initialInput = CodexPromptAssembler.initialInput(
            developerInstruction: makeSystemPrompt(context: context),
            projectRoot: store.supportDirectory,
            sandboxMode: .workspaceWrite
        )
        initialInput += CodexHistoryAdapter.inputItems(for: conversation.messages)
        // startRun 已把本次用户提问追加进 conversation.messages；仅当历史末尾
        // 不是同一 prompt 时才追加，避免同一条提问重复进入模型（Review P1-3）。
        let lastHistoryUserText = conversation.messages.last(where: { $0.role == .user })?.content
        if lastHistoryUserText != effectivePrompt {
            initialInput.append(.message(CodexInputMessage(
                role: "user",
                content: [CodexInputContent(type: "input_text", text: effectivePrompt)]
            )))
        }

        // 3) 宿主与 runner：审批复用旧卡；科研桥接；压缩 90% 阈值。
        // journal 提前创建：研究执行钩子与事件闭包都通过它读写会话，避免捕获 inout。
        let journal = CodexTurnJournal(conversation: conversation)
        let approval = makeCodexApprovalHandler(state: state, conversationID: conversation.id)
        let researchBox = CodexResearchBridgeBox()
        let research = CodexResearchBridge(
            store: store,
            context: context,
            modelClient: responsesClient,
            modelName: profile.modelID,
            canvasTools: canvasTools,
            permissionSettings: { [weak self] in self?.store.settings.agentPermissions ?? AgentPermissionSettings() },
            researchOperation: { [weak self] call, initiator in
                guard let self,
                      let kind = self.executionToolKind(call.name) else { return nil }
                let wire = ModelWireToolCall(id: call.callID, name: call.name, argumentsJSON: call.arguments)
                // 复用既有完整流程：权限/固定操作审批（文献外发、数据分析、化学）、
                // 执行、产物登记与 literatureItems 都在其中。
                let result = try await self.executeResearchOperation(
                    kind: kind,
                    call: wire,
                    context: context,
                    conversation: journal.conversation,
                    state: state,
                    initiator: initiator
                )
                if initiator != nil {
                    // 子代理以自己的 callID 保存产物/文献；记录到当前活跃父代理，
                    // 完成后只合并该父的子调用，避免第二次 spawn 混入第一次产物。
                    if let parentID = researchBox.bridge?.activeParentCallID {
                        state.subagentCallIDsByParent[parentID, default: []].insert(call.callID)
                    }
                }
                // 研究执行可能更新 literatureItems/消息，回写 journal。
                return result.text
            },
            webOperation: { [weak self] call in
                guard let self else { return nil }
                let wire = ModelWireToolCall(id: call.callID, name: call.name, argumentsJSON: call.arguments)
                if call.name == "web_search" {
                    // 搜索是只读公开查询；权限矩阵在桥接层已按 networkOutbound 判定，
                    // 这里不再弹第二次审批，也不依赖旧循环的 steps 状态。
                    let result = try await self.executeWebSearch(call: wire)
                    return result.text
                }
                guard BrowserAgentTools.isBrowserTool(call.name) else { return nil }
                // 浏览器审批/状态卡依赖 AgentRunState；新循环共用同一 state，
                // 因此复用旧实现，避免出现“工具已注册但无人执行”。
                let result = try await self.executeBrowserTool(
                    call: wire,
                    conversation: journal.conversation,
                    state: state
                )
                return result.text
            },
            webSearchAutoApprove: { [weak self] in self?.approvalMode != "manual" },
            approve: approval
        )
        researchBox.bridge = research
        let mcpBridge = makeCodexMCPBridgeIfAllowed()
        let host = CodexToolHost(
            rootURL: store.supportDirectory,
            writeGate: store.writeGate,
            permissionSettings: { [weak self] in self?.store.settings.agentPermissions ?? AgentPermissionSettings() },
            conversationID: conversation.id,
            taskGrants: { [weak self] in self?.activeAuthorizationTaskGrants ?? [] },
            prepareAutomaticWrite: { [weak self] change in
                try self?.writeSnapshotStore.createSnapshot(for: change, toolCallID: nil)
            },
            mcp: mcpBridge,
            research: research,
            approve: approval
        )
        let runner = CodexTurnRunner(
            client: responsesClient,
            model: profile.modelID,
            tools: await host.toolDefinitions(),
            maxModelRequests: 12,
            compactor: CodexContextCompactor(),
            summarize: { [weak self] input in
                guard let self else { throw AgentCompactionError.emptySummary }
                return try await self.codexSummarize(input, client: responsesClient, model: profile.modelID)
            },
            executeTool: { call in try await host.execute(call: call) }
        )
        research.lastUserText = effectivePrompt
        activeCodexRunners[conversation.id] = runner
        activeCodexResearch[conversation.id] = research
        defer {
            activeCodexRunners[conversation.id] = nil
            activeCodexResearch[conversation.id] = nil
            host.shutdown()
            if let mcpBridge { Task { await mcpBridge.shutdown() } }
        }

        // rollout 双写（AgentStore 仍是 UI 主历史；rollout 供 Codex 语义 resume/fork）。
        let rollout = codexThreadStore ?? (try? CodexThreadStore.standard(rootURL: store.supportDirectory))
        let threadID = conversation.id.uuidString
        try? rollout?.recordUserPrompt(threadID: threadID, text: effectivePrompt)
        try? rollout?.append(threadID: threadID, record: .init(payload: .event(.turnStarted)))

        // 4) 执行 + 状态翻译（旧 UI 实时渲染 streaming/steps/审批卡）。
        // 事件闭包即时持久化 assistant(call)→tool(output) 交错序列（P1-4）。
        // 所有退出路径（含模型错误/审批取消）都必须调用 syncJournal，
        // 否则 startRun 会用 turn 开始时的旧 conversation 覆盖新记录（Review P1-2）。
        var persistedSteerCount = 0
        func syncJournal() {
            // steer 不只在成功收尾落盘：取消/模型错误时也要保留用户已追加输入。
            if state.steerTexts.count > persistedSteerCount {
                for text in state.steerTexts[persistedSteerCount...] {
                    journal.conversation.messages.append(AgentMessage(role: .user, content: text))
                }
                persistedSteerCount = state.steerTexts.count
            }
            journal.mergeResearchState(research.state)
            journal.sync(to: &conversation)
        }
        do {
            let result = try await runner.run(initialInput: initialInput) { [weak self] event in
                guard let self else { return }
                switch event {
                case .model(.outputTextDelta(let delta)):
                    state.streamingText += delta
                case .model(.completed(_, let usage)):
                    if let usage { state.tokenUsage = usage }
                case .model:
                    break
                case .toolStarted(let call):
                    let wire = ModelWireToolCall(id: call.callID, name: call.name, argumentsJSON: call.arguments)
                    self.upsertStep(state: state, call: wire, status: .running, detail: "执行中")
                    self.persistAssistantToolCall(call, journal: journal)
                    self.agentStore.update(journal.conversation)
                case .toolCompleted(let call, let output):
                    let wire = ModelWireToolCall(id: call.callID, name: call.name, argumentsJSON: call.arguments)
                    // 拒绝/取消后 host 仍会回填错误文本；活动项必须保持拒绝态，
                    // 不能被通用 completed 事件覆盖成"成功"。
                    let priorStatus = state.steps.first(where: { $0.id == call.callID })?.status
                    if priorStatus == .rejected {
                        self.upsertStep(state: state, call: wire, status: .rejected, detail: "用户拒绝或本轮已取消，未执行")
                    } else {
                        self.upsertStep(state: state, call: wire, status: .completed, detail: String(output.prefix(160)))
                    }
                    var artifacts = state.executionArtifactPaths[call.callID] ?? []
                    var literature = state.literatureResults[call.callID] ?? []
                    if call.name == "spawn_subagent" {
                        let childIDs = state.subagentCallIDsByParent[call.callID] ?? []
                        for childID in childIDs {
                            artifacts.append(contentsOf: state.executionArtifactPaths[childID] ?? [])
                            literature.append(contentsOf: state.literatureResults[childID] ?? [])
                        }
                        state.subagentCallIDsByParent.removeValue(forKey: call.callID)
                        artifacts = Array(Set(artifacts)).sorted()
                        var seen = Set<String>()
                        literature = literature.filter { item in
                            let key = "\(item.title)|\(item.doi)|\(item.url)"
                            return seen.insert(key).inserted
                        }
                    }
                    journal.recordOutput(
                        callID: call.callID,
                        name: call.name,
                        output: output,
                        artifactPaths: artifacts.isEmpty ? nil : artifacts,
                        literatureItems: literature.isEmpty ? nil : literature
                    )
                    self.agentStore.update(journal.conversation)
                case .compactionApplied(let before, let after):
                    state.compactionNote = "上下文已压缩（约 \(before) → \(after) tokens）"
                    self.agentStore.record("codex_compaction", detail: "\(before)→\(after)")
                case .compactionFailed(let reason):
                    state.compactionNote = "上下文压缩未生效：\(reason)"
                    self.agentStore.record("codex_compaction_failed", detail: reason)
                default:
                    break
                }
            }
            // 5) 完成写回：steer 与最终回复（工具观察已在事件中即时落盘）。
            // 先关闭 steer 入口再做最后一次同步，避免 await shutdown 期间
            // 新追加的 steer 被遗漏（Review 第四轮 P2）。
            activeCodexRunners[conversation.id] = nil
            activeCodexResearch[conversation.id] = nil
            syncJournal()
            writeBack(&conversation, state: state, finalText: result.text)
            state.tokenUsage = result.usage ?? state.tokenUsage
            state.streamingText = ""
            await mcpBridge?.shutdown()
            try? rollout?.append(threadID: threadID, record: .init(payload: .event(
                .turnCompleted(usage: CodexUsage(
                    inputTokens: result.usage?.inputTokens ?? 0,
                    outputTokens: result.usage?.outputTokens ?? 0
                ))
            )))
            agentStore.record(
                "codex_loop_turn",
                detail: "requests=\(result.modelRequestCount) tools=\(result.toolCallCount)"
            )
        } catch let error as CodexTurnInterrupted {
            // 打断：已完成观察已即时落盘；partial 文本写回，清空流式缓冲避免
            // 外层 preservePartialStream 重复追加。
            activeCodexRunners[conversation.id] = nil
            activeCodexResearch[conversation.id] = nil
            syncJournal()
            writeBack(&conversation, state: state, finalText: error.partial.text)
            state.tokenUsage = error.partial.usage ?? state.tokenUsage
            state.streamingText = ""
            await mcpBridge?.shutdown()
            try? rollout?.append(threadID: threadID, record: .init(payload: .event(.turnFailed(message: "interrupted"))))
            // 交给 startRun 的 CancellationError 分支，展示可读的"已取消"而非
            // CodexTurnInterrupted 泛化错误；partial 已在上面写回，外层不会重复追加。
            throw CancellationError()
        } catch let error as CodexTurnCancelled {
            // 审批卡"取消本轮"：按用户取消收尾（保留已流出的部分文本）。
            activeCodexRunners[conversation.id] = nil
            activeCodexResearch[conversation.id] = nil
            syncJournal()
            state.isCancellationRequested = true
            await mcpBridge?.shutdown()
            throw error
        } catch {
            // 模型失败/超时等非取消错误同样保留本轮 call/output 与科研状态。
            activeCodexRunners[conversation.id] = nil
            activeCodexResearch[conversation.id] = nil
            syncJournal()
            await mcpBridge?.shutdown()
            throw error
        }
        agentStore.update(conversation)
    }

    /// 把 function_call 记录为独立 assistant 消息，紧随其后由 recordOutput
    /// 追加 tool 消息——保持 Responses 要求的 call→output 相邻顺序（P1-4）。
    private func persistAssistantToolCall(_ call: CodexToolCall, journal: CodexTurnJournal) {
        guard !journal.recordedCallIDs.contains(call.callID) else { return }
        journal.conversation.messages.append(AgentMessage(
            role: .assistant,
            content: "",
            toolCalls: [AgentToolCall(
                id: call.callID, name: call.name, argumentsJSON: call.arguments, status: .running
            )]
        ))
        journal.markRecorded(call.callID)
    }

    private func writeBack(
        _ conversation: inout AgentConversation,
        state: AgentRunState,
        finalText: String
    ) {
        // steer 消息由 syncJournal 在所有退出路径统一落盘（工具观察之后、最终回复之前）。
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            // 若最后一条是本轮 assistant toolCall 消息，把累计文本并入；
            // 否则新建 assistant 最终回复。
            if let index = conversation.messages.indices.last,
               conversation.messages[index].role == .assistant,
               !conversation.messages[index].toolCalls.isEmpty,
               conversation.messages[index].content.isEmpty {
                conversation.messages[index].content = trimmed
                for callIndex in conversation.messages[index].toolCalls.indices {
                    conversation.messages[index].toolCalls[callIndex].status = .completed
                }
            } else {
                conversation.messages.append(AgentMessage(role: .assistant, content: trimmed))
            }
        }
    }

    /// 压缩摘要生成（新循环注入点）；失败抛错 → runner 降级保留原上下文。
    private func codexSummarize(
        _ input: [CodexResponseInputItem],
        client: CodexResponsesClient,
        model: String
    ) async throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let raw = (try? encoder.encode(input)) ?? Data()
        let excerpt = String(data: raw.prefix(16_000), encoding: .utf8) ?? ""
        guard !excerpt.isEmpty else { throw AgentCompactionError.emptySummary }
        let request = CodexResponsesRequest(
            model: model,
            stream: true,
            input: [.message(CodexInputMessage(
                role: "user",
                content: [CodexInputContent(
                    type: "input_text",
                    text: "把以下对话历史压缩为三段中文摘要：intent / currentWork / pending。只输出摘要正文。\n" + excerpt
                )]
            ))],
            tools: [],
            toolChoice: nil,
            parallelToolCalls: false,
            store: false
        )
        var text = ""
        let result = try await client.stream(request) { event in
            if case .outputTextDelta(let delta) = event { text += delta }
        }
        if text.isEmpty {
            for item in result.outputItems {
                if case .message(let message) = item {
                    for content in message.content where content.type == "output_text" {
                        text += content.text ?? ""
                    }
                }
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentCompactionError.emptySummary }
        return trimmed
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
            : basePrompt + "\n\n" + Self.webSearchPrompt + "\n\n" + BrowserAgentTools.systemPromptAddendum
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
            let inputCharacters = wireCharacterCount(conversation.messages.dropLast())
            try budgetState.recordModel(inputCharacters: inputCharacters)
            state.streamingText = ""
            try await compactConversationIfNeeded(
                conversation: &conversation, state: state, profile: profile,
                client: client, stepIndex: stepIndex
            )
            let assistantID = UUID()
            var assistant = AgentMessage(id: assistantID, role: .assistant, content: "")
            if let speaker {
                assistant.authorID = speaker.id
                assistant.authorName = speaker.name
                assistant.authorRole = speaker.isConvenor ? "召集人" : "成员"
            }
            conversation.messages.append(assistant)

            var wireMessages = conversation.messages.dropLast().map(Self.makeWireMessage)
            if stepIndex == 0, let packet = state.contextPacket,
               let userIndex = wireMessages.lastIndex(where: { $0.role == "user" }) {
                wireMessages[userIndex].content = packet.userMessage
            }
            let modelStarted = Date()
            recordEvent(
                AgentRunEvent.Kind.modelStarted,
                title: "模型第 \(stepIndex + 1) 轮",
                detail: "正在生成回答或选择工具…",
                to: state,
                attempt: stepIndex + 1
            )
            let turn = try await client.streamTurn(
                systemPrompt: systemPrompt,
                messages: wireMessages,
                tools: toolDefinitions
            ) { delta in
                state.streamingText += delta
            }
            recordEvent(
                AgentRunEvent.Kind.modelCompleted,
                title: "第 \(stepIndex + 1) 轮响应完成",
                detail: turn.toolCalls.isEmpty ? "生成正式回答" : "请求 \(turn.toolCalls.count) 个工具调用",
                status: "success",
                to: state,
                duration: Date().timeIntervalSince(modelStarted),
                attempt: stepIndex + 1
            )
            if let reasoning = turn.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines), !reasoning.isEmpty {
                state.reasoningSummaries.append(reasoning)
                recordEvent(
                    AgentRunEvent.Kind.reasoning,
                    title: "提供商返回的推理摘要",
                    detail: reasoning,
                    to: state,
                    attempt: stepIndex + 1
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

            var parallelResults: [String: AgentToolBatchResult] = [:]
            var permissionCache: [String: (request: AgentPermissionRequest, effect: AgentPermissionEffect)] = [:]
            for (callIndex, call) in turn.toolCalls.enumerated() {
                try Task.checkCancellation()
                try ensureWorkspaceWritesActive()
                if AgentParallelToolRunner.supportedTools.contains(call.name), parallelResults[call.id] == nil {
                    var candidates: [ModelWireToolCall] = []
                    var index = callIndex
                    while index < turn.toolCalls.count,
                          AgentParallelToolRunner.supportedTools.contains(turn.toolCalls[index].name) {
                        let candidate = turn.toolCalls[index]
                        if let permission = evaluatePermission(for: candidate, conversation: conversation, state: state) {
                            permissionCache[candidate.id] = permission
                            if case .allowWithoutPrompt = permission.effect { candidates.append(candidate) }
                        } else {
                            candidates.append(candidate)
                        }
                        index += 1
                    }
                    if candidates.count > 1 {
                        let groupID = "read-batch-\(UUID().uuidString.prefix(8))"
                        let batchStarted = Date()
                        let results = await AgentParallelToolRunner.run(candidates, rootURL: store.supportDirectory)
                        for result in results { parallelResults[result.callID] = result }
                        recordEvent(
                            AgentRunEvent.Kind.toolCompleted,
                            title: "只读工具并行完成",
                            detail: "\(results.count) 个查询 · \(results.filter(\.failed).count) 个失败",
                            status: results.contains(where: \.failed) ? "warning" : "success",
                            to: state,
                            duration: Date().timeIntervalSince(batchStarted),
                            concurrencyGroup: groupID
                        )
                    }
                }
                try budgetState.recordTool()
                upsertStep(state: state, call: call, status: .running, detail: "正在执行")
                let toolStarted = Date()
                recordEvent(
                    AgentRunEvent.Kind.toolStarted,
                    title: toolTitle(call.name),
                    detail: toolArgumentSummary(call),
                    status: "running",
                    to: state,
                    toolCallID: call.id
                )
                var resultText = ""
                var status: ToolCallStatus = .completed
                var permissionBlocked = false
                var failureKind: String?

                if toolLoopGuard.shouldBlock(name: call.name, argumentsJSON: call.argumentsJSON) {
                    resultText = "已连续多次以完全相同的参数调用 \(call.name)，且没有产生新的状态变化。本次调用已拦截；请改用其他查询、读取最新结果，或向用户说明阻塞点。"
                    status = .rejected
                    failureKind = "repeated_identical_call"
                    upsertStep(state: state, call: call, status: .rejected, detail: "重复调用已拦截")
                    conversation.messages.append(AgentMessage(role: .tool, content: resultText, toolCallID: call.id, toolName: call.name))
                    recordEvent(AgentRunEvent.Kind.error, title: "重复工具调用已拦截", detail: call.name, status: "warning", to: state, toolCallID: call.id, toolName: call.name, errorKind: "repeated_identical_call")
                    continue
                }

                if let parallelResult = parallelResults[call.id] {
                    resultText = parallelResult.resultText
                    status = parallelResult.failed ? .failed : .completed
                    failureKind = parallelResult.failed ? "tool_execution" : nil
                    upsertStep(state: state, call: call, status: status, detail: parallelResult.failed ? "查询失败" : "并行只读查询完成")
                } else {
                do {
                    let permission = permissionCache[call.id] ?? evaluatePermission(for: call, conversation: conversation, state: state)
                    if let permission, case .deny(let reason) = permission.effect {
                        resultText = "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
                        status = .rejected
                        permissionBlocked = true
                        upsertStep(state: state, call: call, status: .rejected, detail: "权限矩阵禁止")
                        recordEvent(AgentRunEvent.Kind.approvalResolved, title: "权限规则已拒绝", detail: resultText, status: "cancelled", to: state, toolCallID: call.id)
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
                    if call.name == "web_search" {
                        // 与文献检索一致：外发查询默认需要一次批准；自动审批/
                        // 任务授权或显式允许规则放行，拒绝时不发出网络请求。
                        if let permission {
                            let decision = await requestResearchOperationApproval(
                                state: state,
                                conversationID: conversation.id,
                                call: call,
                                kind: .webSearch,
                                summary: "将把搜索词发送到公开搜索服务（cn.bing.com），不会上传项目文件、PDF 或密钥。",
                                permission: permission
                            )
                            if decision != true || Task.isCancelled || state.isCancellationRequested {
                                resultText = decision == false
                                    ? "用户未批准这次全网搜索；没有发送网络请求。不要声称已检索。"
                                    : "搜索已取消，没有发送网络请求。"
                                status = .rejected
                                permissionBlocked = true
                                upsertStep(state: state, call: call, status: .rejected, detail: "未批准，未联网")
                                clearApprovalPresentation(state)
                                conversation.messages.append(AgentMessage(
                                    role: .tool, content: resultText, toolCallID: call.id, toolName: call.name
                                ))
                                agentStore.update(conversation)
                                continue
                            }
                            clearApprovalPresentation(state)
                        }
                        let searchResult = try await executeWebSearch(call: call)
                        resultText = searchResult.text
                        status = searchResult.status
                        upsertStep(state: state, call: call, status: status, detail: searchResult.detail)
                        if let messageIndex = conversation.messages.firstIndex(where: { $0.id == assistantID }),
                           let callIndex = conversation.messages[messageIndex].toolCalls.firstIndex(where: { $0.id == call.id }) {
                            conversation.messages[messageIndex].toolCalls[callIndex].status = status
                            conversation.messages[messageIndex].toolCalls[callIndex].result = resultText
                        }
                        let eventKind = status == .failed ? AgentRunEvent.Kind.error : AgentRunEvent.Kind.toolCompleted
                        recordEvent(
                            eventKind,
                            title: toolTitle(call.name),
                            detail: resultText,
                            status: status == .failed ? "error" : "success",
                            to: state,
                            toolCallID: call.id,
                            duration: Date().timeIntervalSince(toolStarted)
                        )
                        conversation.messages.append(AgentMessage(
                            role: .tool,
                            content: resultText,
                            toolCallID: call.id,
                            toolName: call.name
                        ))
                        agentStore.update(conversation)
                        continue
                    } else if BrowserAgentTools.isBrowserTool(call.name) {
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
                        recordEvent(
                            eventKind,
                            title: toolTitle(call.name),
                            detail: "状态：\(status.rawValue)\(resultText.isEmpty ? "" : " · \(resultText)")",
                            status: status == .failed ? "error" : status == .rejected ? "cancelled" : "success",
                            to: state,
                            toolCallID: call.id,
                            duration: Date().timeIntervalSince(toolStarted)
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
                    if call.name == "spawn_subagent" {
                        resultText = try await executeSubagentTool(
                            call: call, client: client, conversation: conversation, state: state
                        )
                        status = .completed
                        upsertStep(state: state, call: call, status: .completed, detail: "子代理已返回摘要")
                    } else if AgentCanvasTools.isCanvasTool(call.name) {
                        if ["canvas_describe", "canvas_read_node"].contains(call.name) {
                            let canvasResult = try executeCanvasReadTool(call: call)
                            resultText = canvasResult
                            status = .completed
                            upsertStep(state: state, call: call, status: status, detail: "只读画布查询完成")
                        } else {
                            let proposal = try makeCanvasProposal(call: call, conversation: conversation)
                            resultText = "画布变更提案已生成，尚未写入；等待用户审批。"
                            status = .awaitingApproval
                            upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待画布写入批准")
                            let decision = await requestCanvasApproval(
                                state: state, conversationID: conversation.id, call: call, proposal: proposal
                            )
                            if Task.isCancelled || state.isCancellationRequested || decision == nil {
                                status = .rejected
                                resultText = "任务已取消，画布未修改。"
                            } else if decision == true {
                                resultText = try commitCanvasProposal(proposal, conversation: &conversation)
                                status = .completed
                            } else {
                                status = .rejected
                                resultText = "用户拒绝了画布变更；画布未修改。不要绕过审批重试。"
                            }
                            clearApprovalPresentation(state)
                        }
                    } else {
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
                    } else if let memory = result.memoryProposal {
                        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待记忆写入确认")
                        let decision = await requestMemoryApproval(
                            state: state, conversationID: conversation.id, call: call, proposal: memory
                        )
                        if Task.isCancelled || state.isCancellationRequested || decision == nil {
                            status = .rejected
                            resultText = "任务已取消，记忆提案未写入。"
                        } else if decision == true {
                            do {
                                _ = try memoryLayer(context: context).approve(memory.id)
                                resultText = "用户已批准，记忆已写入对应层级的索引；没有覆盖手工补充段。"
                                status = .completed
                            } catch {
                                status = .failed
                                resultText = "记忆批准后写入失败：\(error.localizedDescription)"
                            }
                        } else {
                            try? memoryLayer(context: context).reject(memory.id)
                            status = .rejected
                            resultText = "用户拒绝了记忆提案；正式记忆未修改。"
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
                    } // canvas/generic tool branch
                    } // !permissionBlocked
                } catch WorkspaceStoreError.inactive {
                    // A suspended session must not turn a late tool result into
                    // an audit event or conversation update in the old store.
                    throw WorkspaceStoreError.inactive
                } catch {
                    status = .failed
                    failureKind = errorKind(for: error)
                    resultText = "工具执行失败：\(error.localizedDescription)"
                    agentStore.record("tool_error", detail: "\(call.name): \(error.localizedDescription)")
                    upsertStep(state: state, call: call, status: .failed, detail: error.localizedDescription)
                }
                } // non-parallel execution

                syncPlanStep(call: call, status: status, detail: resultText, conversation: &conversation)
                try ensureWorkspaceWritesActive()
                recordActualReadIfPossible(call: call, resultText: resultText, state: state)
                resultText = normalizedObservation(resultText, toolName: call.name)
                let eventKind = status == .failed ? AgentRunEvent.Kind.error : AgentRunEvent.Kind.toolCompleted
                recordEvent(
                    eventKind,
                    title: toolTitle(call.name),
                    detail: "状态：\(status.rawValue)\(resultText.isEmpty ? "" : " · \(resultText)")",
                    status: status == .failed ? "error" : status == .rejected ? "cancelled" : "success",
                    to: state,
                    toolCallID: call.id,
                    duration: Date().timeIntervalSince(toolStarted),
                    toolName: call.name,
                    planIndex: currentPlanIndex(for: call, conversation: conversation),
                    errorKind: failureKind ?? (status == .rejected ? "rejected" : nil)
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

    private func compactConversationIfNeeded(
        conversation: inout AgentConversation,
        state: AgentRunState,
        profile: ModelProfile,
        client: any AgentModelClient,
        stepIndex: Int
    ) async throws {
        guard stepIndex == 0, !compactionDisabledConversations.contains(conversation.id) else { return }
        let before = AgentCompaction.estimatedCharacterCount(of: conversation.messages)
        let policy = AgentCompactionPolicy(profile: profile)
        let level = policy.level(forCharacterCount: before)
        guard level != .none else { return }

        if level == .microcompact {
            let compacted = AgentCompaction.microcompact(messages: conversation.messages)
            let after = AgentCompaction.estimatedCharacterCount(of: compacted)
            guard after < before else { return }
            conversation.messages = compacted
            conversation.updatedAt = Date()
            agentStore.update(conversation)
            recordEvent(
                AgentRunEvent.Kind.context,
                title: "旧工具观察已折叠",
                detail: "上下文 \(before) → \(after) 字符；最近工具结果保留原文",
                status: "success", to: state, attempt: 1,
                inputTokens: before / 3, outputTokens: after / 3
            )
            return
        }

        let original = conversation.messages
        do {
            let summaryMessages = original.suffix(12).map(Self.makeWireMessage)
            let prompt = """
            你是对话压缩器。禁止调用任何工具，只输出一个 JSON 对象，不要 Markdown 围栏之外的解释。
            字段：intent, constraints, keyConcepts, files[{path,role,snippet}], errorsAndFixes,
            decisions, discoveries, userMessagesVerbatim, pendingTasks, currentWork, nextStep。
            intent/currentWork 必填；用户硬约束、否定指令、文件路径、未决任务必须逐字保留。
            """
            let turn = try await client.streamTurn(
                systemPrompt: prompt,
                messages: summaryMessages,
                tools: [],
                onText: { _ in }
            )
            var summary = try AgentConversationSummary.parse(turn.text)
            summary = summary.mergingUserMessages(from: original)
            summary.constraints = Array(summary.constraints.prefix(30))
            summary.pendingTasks = Array(summary.pendingTasks.prefix(30))
            var compacted = try AgentCompaction.buildCompactedMessages(
                original: original, summary: summary, recentTail: policy.recentTailTokenBudget,
                charsPerToken: policy.charsPerToken
            )
            if let plan = conversation.plan, !plan.steps.isEmpty, compacted.first != nil {
                let planText = plan.steps.enumerated().map { index, step in
                    "\(index + 1). [\(step.status.rawValue)] \(step.title)"
                }.joined(separator: "\n")
                compacted[0].content += "\n\n## 当前计划（运行时状态）\n\(planText)"
            }
            let after = AgentCompaction.estimatedCharacterCount(of: compacted)
            conversation.messages = compacted
            conversation.updatedAt = Date()
            agentStore.update(conversation)
            lastCompactionAt = Date()
            persistCompactionSummary(summary, conversationID: conversation.id)
            recordEvent(
                AgentRunEvent.Kind.context,
                title: "上下文已压缩",
                detail: "结构化交接摘要 + 近端原文；\(before) → \(after) 字符。任务约束与用户原话已保留。",
                status: "success", to: state, attempt: 1,
                inputTokens: before / 3, outputTokens: after / 3
            )
        } catch {
            if AgentCompaction.shouldDisableAfterFailure(error) {
                compactionDisabledConversations.insert(conversation.id)
            }
            let disabled = compactionDisabledConversations.contains(conversation.id)
            recordEvent(
                AgentRunEvent.Kind.error,
                title: "上下文压缩未完成",
                detail: "\(error.localizedDescription) 已保留原始对话\(disabled ? "，本会话停用自动压缩" : "")。",
                status: "warning", to: state, errorKind: "compaction_failed"
            )
        }
    }

    private func persistCompactionSummary(_ summary: AgentConversationSummary, conversationID: UUID) {
        let directory = store.supportDirectory
            .appendingPathComponent("Runs", isDirectory: true)
            .appendingPathComponent("Compaction", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(conversationID.uuidString).md")
        let clean = AgentEventSanitizer.sanitize(summary.renderedMarkdown).text
        try? clean.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func wireCharacterCount(_ messages: some Collection<AgentMessage>) -> Int {
        messages.reduce(0) { total, message in
            total + (message.content.count) + message.toolCalls.reduce(0) { $0 + $1.argumentsJSON.count + ($1.result?.count ?? 0) }
        }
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

    // MARK: - Web search

    private func executeWebSearch(call: ModelWireToolCall) async throws -> (text: String, status: ToolCallStatus, detail: String) {
        let arguments = try BrowserAgentTools.arguments(from: call.argumentsJSON)
        let query = try requiredString("query", in: arguments, maxLength: 500)
        let count = min(max(arguments["count"] as? Int ?? 6, 1), 10)
        var client = WebSearchClient()
        client.maxResults = count
        do {
            let results = try await client.search(query: query)
            let text = results.enumerated().map { index, result in
                "[\(index + 1)] \(result.title)\nURL: \(result.url.absoluteString)\n摘要：\(result.snippet)"
            }.joined(separator: "\n\n")
            return (text, .completed, "找到 \(results.count) 条公开网页结果")
        } catch {
            return ("搜索失败：\(error.localizedDescription) 可改用 browser_navigate 直接打开搜索引擎或目标网站。", .failed, "网页搜索失败")
        }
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
        var permission = permissionRequest(for: call, conversationID: conversationID)
        // Browser requests carry the currently visible URL. Prefer the
        // normalized destination supplied by the navigation action itself.
        if let destination, var updated = permission {
            updated.serviceTarget = AgentPermissionEngine.normalizedServiceHost(destination)
            if updated.scopePath == nil || updated.scopePath?.isEmpty == true {
                updated.scopePath = destination
            }
            permission = updated
        }
        if let permission {
            state.permissionRequests[call.id] = permission
        }
        let effect = permission.map {
            AgentPermissionEngine.decision(
                for: $0,
                settings: store.settings.agentPermissions,
                taskGrants: activeAuthorizationTaskGrants
            )
        } ?? .ask
        if case .deny = effect {
            if let permission { recordPermission(effect, request: permission, reason: "权限规则或硬性保护拒绝浏览器操作") }
            return false
        }
        if effect == .allowWithoutPrompt {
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
                requiresDangerousConfirmation: permission.map(AgentPermissionEngine.requiresSecondConfirmation) ?? false,
                supportsRemembering: permission.map(AgentPermissionEngine.canRememberForTask) ?? false
            )
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.browserApproval = request
            upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待浏览器操作批准")
            browserController.presentApproval(request)
            // 普通对话没有常驻任务面板：通知界面自动打开浏览器，用户才能看到
            // 当前页面并决定是否允许导航/点击/输入。
            NotificationCenter.default.post(name: .researchOSBrowserDidRequestApproval, object: nil)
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

    private func resolveBrowserApproval(
        id: UUID,
        approved: Bool,
        dangerousConfirmed: Bool = false,
        rememberScope: AgentApprovalRememberScope = .once
    ) {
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
            if approved {
                rememberApproval(rememberScope, request: permissionRequest)
            }
            recordPermission(
                approved ? .allowWithoutPrompt : .deny("用户拒绝本次浏览器操作"),
                request: permissionRequest,
                approvalID: id,
                reason: approved ? "用户已批准本次浏览器操作（\(rememberScope.title)）" : "用户拒绝本次浏览器操作"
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
        state: AgentRunState,
        initiator: String? = nil
    ) async throws -> (text: String, status: ToolCallStatus, detail: String) {
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        if kind == .literatureSearch {
            return try await executeLiteratureSearch(
                call: call, arguments: arguments, conversation: conversation,
                state: state, initiator: initiator
            )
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
        case .webSearch:
            throw ResearchToolError.invalidArguments("全网搜索由专用流程处理")
        }

        state.preparedExecutions[call.id] = prepared
        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待一次性执行批准")
        let decision = await requestExecutionApproval(
            state: state,
            conversationID: conversation.id,
            call: call,
            prepared: prepared,
            kind: kind,
            summary: summary,
            initiator: initiator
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
        state: AgentRunState,
        initiator: String? = nil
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
            summary: "将向 https://api.crossref.org/works 发送查询词“\(query)”，最多返回 \(maxResults) 条公开题录。不会上传 PDF、项目资料或 API Key，也不会自动下载文献。",
            initiator: initiator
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
        summary: String,
        initiator: String? = nil
    ) async -> Bool? {
        let permission = kind == .literatureSearch
            ? permissionRequest(for: call, conversationID: conversationID)
            : nil
        let effect = permission.map { AgentPermissionEngine.decision(for: $0, settings: store.settings.agentPermissions) } ?? .ask
        // A delegated call never inherits the parent's automatic approval
        // mode: the user must explicitly approve the child's concrete action.
        if initiator == nil, approvalMode != "manual",
           effect == .allowWithoutPrompt || (permission == nil && approvalMode != "manual") {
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
        let baseTitle: String
        switch kind {
        case .chemistry: baseTitle = "允许计算分子描述符？"
        case .literatureSearch: baseTitle = "允许检索公开文献？"
        default: baseTitle = "允许分析数据集？"
        }
        let pending = PendingApproval(
            conversationID: conversationID,
            toolCallID: call.id,
            title: initiator.map { "\($0)：\(baseTitle)" } ?? baseTitle,
            summary: initiator.map { "\($0)发起本次操作。\n\n\(summary)" } ?? summary,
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
        return await waitForApproval(state: state, call: call, pending: pending)
    }

    /// 全网搜索的外发查询审批。允许规则/任务授权直接放行；其余情况复用
    /// 统一审批卡（含“本任务/始终允许”和二次确认），拒绝时不发起请求。
    private func requestResearchOperationApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        kind: ResearchApprovalKind,
        summary: String,
        permission: (request: AgentPermissionRequest, effect: AgentPermissionEffect)
    ) async -> Bool? {
        if permission.effect == .allowWithoutPrompt || approvalMode != "manual" {
            recordEvent(
                AgentRunEvent.Kind.approvalResolved,
                title: "已自动批准全网搜索",
                detail: summary,
                status: "success",
                to: state,
                toolCallID: call.id
            )
            return true
        }
        let pending = PendingApproval(
            conversationID: conversationID,
            toolCallID: call.id,
            title: "允许发送全网搜索查询？",
            summary: summary,
            action: ResearchApprovalAction(
                kind: kind,
                inputSummary: summary,
                destination: "cn.bing.com"
            ),
            requiresDangerousConfirmation: AgentPermissionEngine.requiresSecondConfirmation(permission.request)
        )
        return await waitForApproval(state: state, call: call, pending: pending)
    }

    /// Waits for the exact live approval. Cancelling the calling model/tool
    /// task must also resolve its continuation; otherwise a subagent timeout
    /// can leave a hidden approval card and suspended task behind.
    private func waitForApproval(
        state: AgentRunState,
        call: ModelWireToolCall,
        pending: PendingApproval
    ) async -> Bool? {
        let approvalID = pending.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled && !state.isCancellationRequested else {
                    continuation.resume(returning: nil)
                    return
                }
                state.approvalContinuation = continuation
                state.approvalToolCallID = call.id
                state.pendingApproval = pending
            }
        } onCancel: {
            Task { @MainActor in
                guard state.approvalToolCallID == call.id,
                      state.pendingApproval?.id == approvalID,
                      let continuation = state.approvalContinuation else { return }
                state.approvalContinuation = nil
                state.approvalToolCallID = nil
                clearApprovalPresentation(state)
                continuation.resume(returning: nil)
            }
        }
    }

    private func requestMemoryApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        proposal: AgentMemoryProposal
    ) async -> Bool? {
        await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.pendingApproval = PendingApproval(
                conversationID: conversationID,
                toolCallID: call.id,
                title: "允许写入长期记忆？",
                summary: "\(proposal.summary)\n\n\(proposal.detail)",
                action: ResearchApprovalAction(kind: .note, inputSummary: proposal.summary),
                memoryProposal: proposal
            )
            upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待记忆写入批准")
            recordEvent(AgentRunEvent.Kind.approvalRequired, title: "记忆写入待批准", detail: proposal.summary, status: "waiting", to: state, toolCallID: call.id)
        }
    }

    private func requestCanvasApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        proposal: AgentCanvasProposal
    ) async -> Bool? {
        await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.pendingApproval = PendingApproval(
                conversationID: conversationID,
                toolCallID: call.id,
                title: "允许修改画布？",
                summary: proposal.reviewText,
                action: ResearchApprovalAction(kind: .fileWrite, inputSummary: proposal.summary),
                canvasProposal: proposal,
                requiresDangerousConfirmation: false
            )
            recordEvent(AgentRunEvent.Kind.approvalRequired, title: "画布变更待批准", detail: proposal.reviewText, status: "waiting", to: state, toolCallID: call.id)
        }
    }

    private func executeCanvasReadTool(call: ModelWireToolCall) throws -> String {
        guard let canvasTools else { throw AgentCanvasError.noWorkflow }
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        switch call.name {
        case "canvas_describe":
            return try canvasTools.describe()
        case "canvas_read_node":
            let node = arguments["node"] as? String ?? arguments["node_id"] as? String ?? ""
            return try canvasTools.readNode(idOrName: node)
        default:
            throw ResearchToolError.unknownTool(call.name)
        }
    }

    private func makeCanvasProposal(call: ModelWireToolCall, conversation: AgentConversation) throws -> AgentCanvasProposal {
        guard let canvasTools else { throw AgentCanvasError.noWorkflow }
        let planStepID = currentPlanIndex(for: call, conversation: conversation).flatMap { index in
            conversation.plan?.steps.indices.contains(index) == true
                ? AgentPlanCanvasBridge.stepToken(conversation.plan!.steps[index])
                : nil
        }
        return try canvasTools.proposeChanges(call.argumentsJSON, toolCallID: call.id, planStepID: planStepID)
    }

    private func commitCanvasProposal(_ proposal: AgentCanvasProposal, conversation: inout AgentConversation) throws -> String {
        guard let canvasTools else { throw AgentCanvasError.noWorkflow }
        let previousWorkflow = workflowStore?.snapshot.workflows.first { $0.id == proposal.workflowID }
        let text = try canvasTools.commit(proposal)
        let didChangeCanvas = previousWorkflow.map { previous in
            workflowStore?.snapshot.workflows.first(where: { $0.id == proposal.workflowID }) != previous
        } ?? false
        do {
            try persistPlanMappings(for: proposal, conversation: &conversation)
        } catch {
            if didChangeCanvas, let previousWorkflow,
               workflowStore?.writeGate?.isActive != false {
                try canvasTools.rollbackCommit(proposal, previous: previousWorkflow)
            }
            throw error
        }
        return text
    }

    private func persistPlanMappings(for proposal: AgentCanvasProposal, conversation: inout AgentConversation) throws {
        guard let plan = conversation.plan else { return }
        let affectedNodes = proposal.operations.compactMap { operation -> WorkflowNode? in
            switch operation {
            case .addNode(let node): node
            case .updateNode(_, let after): after
            case .addEdge: nil
            }
        }
        var mappings: [UUID: UUID] = [:]
        if let raw = proposal.planStepID,
           let stepID = AgentPlanCanvasBridge.stepID(from: raw, plan: plan),
           affectedNodes.count == 1, let node = affectedNodes.first {
            mappings[stepID] = node.id
        }
        for node in affectedNodes {
            if let raw = node.parameters[AgentPlanCanvasBridge.sourceStepParameter]?.stringValue,
               let stepID = UUID(uuidString: raw) {
                mappings[stepID] = node.id
            }
        }
        try persistPlanMappings(mappings, conversation: &conversation)
    }

    private func persistPlanMappings(_ mappings: [UUID: UUID], conversation: inout AgentConversation) throws {
        guard let plan = conversation.plan, !mappings.isEmpty else { return }
        var updated = plan
        var changed = false
        for index in updated.steps.indices {
            guard let nodeID = mappings[updated.steps[index].id],
                  updated.steps[index].canvasNodeID != nodeID else { continue }
            updated.steps[index].canvasNodeID = nodeID
            updated.steps[index].updatedAt = Date()
            changed = true
        }
        guard changed else { return }
        updated.updatedAt = Date()
        var updatedConversation = conversation
        updatedConversation.plan = updated
        try agentStore.updateOrThrow(updatedConversation)
        conversation = updatedConversation
    }

    struct PlanCanvasGenerationResult {
        var text: String
        var workflowID: UUID
        var nodeIDs: [UUID]
        var didWrite: Bool
    }

    /// User-confirmed batch action from AgentPlanCard. The confirmation is
    /// supplied by the view; this method still runs the normal proposal
    /// validation, write-gate and atomic commit checks.
    func generatePlanOnCanvas(conversation: AgentConversation) async throws -> PlanCanvasGenerationResult {
        guard let plan = conversation.plan else { throw AgentCanvasError.invalidArguments("当前没有可生成的计划") }
        guard let workflowStore, let workflowID = activeWorkflowID ?? workflowStore.snapshot.selectedWorkflowID,
              let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == workflowID }) else {
            throw AgentCanvasError.noWorkflow
        }
        let build = try AgentPlanCanvasBridge.makeProposal(plan: plan, workflow: workflow)
        var updatedConversation = conversation
        let allMappings = Dictionary(uniqueKeysWithValues: build.nodeIDsByStepID.compactMap { raw, nodeID in
            UUID(uuidString: raw).map { ($0, nodeID) }
        })
        guard !build.arguments.isEmpty else {
            try persistPlanMappings(allMappings, conversation: &updatedConversation)
            return PlanCanvasGenerationResult(
                text: "计划步骤均已有画布映射，没有重复创建节点。",
                workflowID: workflow.id,
                nodeIDs: Array(build.nodeIDsByStepID.values), didWrite: false
            )
        }
        let tools = AgentCanvasTools(store: workflowStore, workflowID: workflow.id, ledger: canvasCommitLedger)
        // A batch ID is intentionally not used as a ledger planStepID: later
        // revisions may add steps. Deterministic node/edge IDs and the current
        // graph fingerprint provide idempotence across repeated clicks.
        let proposal = try tools.proposeChanges(
            arguments: build.arguments,
            toolCallID: "plan-batch-\(plan.id.uuidString)-\(plan.revision)"
        )
        let previous = workflow
        let text = try tools.commit(proposal)
        do {
            try persistPlanMappings(allMappings, conversation: &updatedConversation)
        } catch {
            if workflowStore.writeGate?.isActive != false {
                try tools.rollbackCommit(proposal, previous: previous)
            }
            throw error
        }
        let warning = build.unresolvedDependencies.isEmpty
            ? ""
            : "\n以下依赖未找到兼容且可用的端口，请在画布中手动连接：\n- " + build.unresolvedDependencies.joined(separator: "\n- ")
        return PlanCanvasGenerationResult(
            text: text + warning,
            workflowID: workflow.id,
            nodeIDs: build.newStepIDs.compactMap { build.nodeIDsByStepID[$0.uuidString] },
            didWrite: true
        )
    }

    private func requestWorkspaceApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        proposal: AgentWorkspaceToolProposal
    ) async -> Bool? {
        let permission = permissionRequest(for: call, conversationID: conversationID)
        if var permission {
            switch proposal.kind {
            case .fileChange(let change):
                permission.isDestructive = change.operation == .delete
                permission.modifiesExistingFile = change.operation == .update
                permission.isBulkMutation = AgentPermissionEngine.isLargeWrite(change)
                permission.target = change.relativePath
                permission.scopePath = change.relativePath
            case .command(let command):
                permission.isDestructive = AgentCommandRunner.isDestructive(command.command)
                permission.isReadOnlyCommand = AgentCommandRunner.isReadOnlyCommand(command.command)
                permission.isAutomaticallySafeCommand = AgentCommandRunner.isAutomaticallySafeCommand(command.command)
                permission.target = command.command.joined(separator: " ")
                permission.scopePath = command.workingDirectory
            }
            state.permissionRequests[call.id] = permission
            let effect = AgentPermissionEngine.decision(
                for: permission,
                settings: store.settings.agentPermissions,
                taskGrants: activeAuthorizationTaskGrants
            )
            if case .deny(let reason) = effect {
                recordPermission(effect, request: permission, reason: reason)
                return false
            }
            if effect == .allowWithoutPrompt {
                var snapshotReady = true
                if case .fileChange(let change) = proposal.kind, change.operation == .update {
                    do {
                        try writeSnapshotStore.createSnapshot(for: change, toolCallID: call.id)
                    } catch {
                        // No recoverable before-image means no silent overwrite.
                        snapshotReady = false
                        recordPermission(.ask, request: permission, reason: "快照不可用，转人工确认：\(error.localizedDescription)")
                    }
                }
                if snapshotReady {
                    state.permissionRequests.removeValue(forKey: call.id)
                    recordPermission(effect, request: permission, reason: "智能/任务规则自动批准")
                    return true
                }
            }
        }
        return await withCheckedContinuation { continuation in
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
        let effect = AgentPermissionEngine.decision(
            for: request,
            settings: store.settings.agentPermissions,
            taskGrants: activeAuthorizationTaskGrants
        )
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
        var modifiesExistingFile = false
        var readOnlyCommand = false
        var automaticallySafeCommand = false
        let scopePath: String?
        switch call.name {
        case "read_file", "list_dir", "glob", "grep":
            capability = .readFile
            target = path()
            scopePath = target
        case "write_file":
            capability = .writeFile
            target = path()
            scopePath = target
        case "apply_patch":
            capability = .writeFile
            target = path()
            scopePath = target
            // Patch proposals are classified after parsing. Until then they
            // remain confirmation-gated rather than assuming they are creates.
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
            readOnlyCommand = AgentCommandRunner.isReadOnlyCommand(command)
            automaticallySafeCommand = AgentCommandRunner.isAutomaticallySafeCommand(command)
        case "search_literature", "web_search":
            capability = .networkOutbound
            let isWeb = call.name == "web_search"
            target = "\(isWeb ? "cn.bing.com" : "api.crossref.org"): \((arguments["query"] as? String ?? "").prefix(300))"
            scopePath = isWeb ? "https://cn.bing.com/search" : "https://api.crossref.org/works"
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
            containsOutboundData: outbound,
            modifiesExistingFile: modifiesExistingFile,
            isReadOnlyCommand: readOnlyCommand,
            isAutomaticallySafeCommand: automaticallySafeCommand
        )
    }

    func writeSnapshots() -> [AgentWriteSnapshot] {
        writeSnapshotStore.snapshots()
    }

    func restoreWriteSnapshot(_ snapshot: AgentWriteSnapshot) throws {
        try writeSnapshotStore.restore(snapshot)
        agentStore.record("workspace_snapshot_restored", detail: "\(snapshot.relativePath) | snapshot=\(snapshot.id.uuidString)", approved: true)
    }

    private func rememberApproval(_ scope: AgentApprovalRememberScope, request: AgentPermissionRequest) {
        guard scope != .once, AgentPermissionEngine.canRememberForTask(request) else { return }
        if scope == .task && taskPermissionsPaused { return }
        switch scope {
        case .once:
            return
        case .task:
            guard let conversationID = request.conversationID else { return }
            let exactTarget: String?
            switch request.capability {
            case .executeCommand:
                exactTarget = request.target
            case .browser, .networkOutbound:
                guard let host = AgentPermissionEngine.normalizedServiceHost(request.serviceTarget ?? request.target) else { return }
                exactTarget = host
            case .readFile, .writeFile, .mcp:
                exactTarget = nil
            }
            let grant = AgentTaskPermissionGrant(
                conversationID: conversationID,
                capability: request.capability,
                exactTarget: exactTarget
            )
            if !taskPermissionGrants.contains(where: { $0 == grant }) {
                taskPermissionGrants.append(grant)
            }
        case .always:
            // The approval card explicitly says "current workspace". Do not
            // silently narrow this to a file's parent directory; subdirectory
            // exceptions are created separately in advanced settings.
            let path: String
            let scope: AgentPermissionScope
            switch request.capability {
            case .browser, .networkOutbound:
                guard let host = AgentPermissionEngine.normalizedServiceHost(request.serviceTarget ?? request.target) else { return }
                path = host
                scope = .global
            default:
                path = ""
                scope = .workspace
            }
            AgentPermissionEngine.updateRule(
                capability: request.capability,
                scope: scope,
                path: path,
                decision: .allow,
                settings: &store.settings.agentPermissions
            )
            store.save()
        }
    }

    func revokeTaskPermissions(conversationID: UUID? = nil) {
        if let conversationID {
            taskPermissionGrants.removeAll { $0.conversationID == conversationID }
        } else {
            taskPermissionGrants.removeAll()
        }
    }

    var activeTaskPermissionGrantCount: Int {
        activeAuthorizationTaskGrants.count
    }

    var taskPermissionGrantDetails: [AgentTaskPermissionGrant] {
        taskPermissionGrants
    }

    func revokeTaskPermission(_ grant: AgentTaskPermissionGrant) {
        taskPermissionGrants.removeAll { $0 == grant }
    }

    func pauseAllTaskPermissions() {
        taskPermissionsPaused = true
        revokeTaskPermissions()
    }

    func resumeTaskPermissions() {
        taskPermissionsPaused = false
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
        case "web_search": "全网搜索"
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
        toolName: String? = nil,
        planIndex: Int? = nil,
        errorKind: String? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        concurrencyGroup: String? = nil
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
            toolName: toolName,
            planIndex: planIndex,
            errorKind: errorKind,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            concurrencyGroup: concurrencyGroup
        )
    }

    private func executeSubagentTool(
        call: ModelWireToolCall,
        client: any AgentModelClient,
        conversation: AgentConversation,
        state: AgentRunState
    ) async throws -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        guard let roleRaw = args["role"] as? String, let role = AgentSubagentRole(rawValue: roleRaw),
              let objective = args["objective"] as? String else {
            throw ResearchToolError.invalidArguments("spawn_subagent 需要有效 role 和 objective")
        }
        let latestUserText = conversation.messages.last(where: { $0.role == .user })?.content ?? ""
        let hasDelegationKeyword = ["子代理", "委派", "并行检索", "多个 agent", "subagent"].contains {
            latestUserText.localizedCaseInsensitiveContains($0)
        }
        let hasNegatedDelegation = ["不要委派", "不要使用子代理", "禁止子代理", "无需子代理", "不要并行检索", "do not delegate", "no subagent"].contains {
            latestUserText.localizedCaseInsensitiveContains($0)
        }
        let userRequestedDelegation = hasDelegationKeyword && !hasNegatedDelegation
        let request = AgentSubagentRequest(
            role: role,
            objective: objective,
            contextDigest: args["context_digest"] as? String ?? "",
            deliverableFormat: args["deliverable_format"] as? String ?? "摘要 + 证据 + 产物引用",
            allowedPaths: args["allowed_paths"] as? [String] ?? [],
            explicitlyRequested: userRequestedDelegation
        )
        let allowed = userRequestedDelegation || (args["independent_parallel_work"] as? Bool == true && conversation.plan != nil)
        guard allowed else {
            return "未启动子代理：不满足成本闸门（需明确委派、独立并行或高价值大产出）。请主代理直接完成该步骤。"
        }
        recordEvent(AgentRunEvent.Kind.toolStarted, title: "启动\(role.displayName)", detail: objective, status: "running", to: state, toolCallID: call.id, toolName: call.name)
        let runner = AgentSubagentRunner(scheduleTimeout: subagentTimeoutScheduler)
        var executedArtifactPaths: [String] = []
        var result = await runner.run(request: request, client: client, tools: toolDefinitions) { [weak self] toolCall in
            guard let self else { throw AgentSubagentRunnerError.denied("运行时已释放") }
            guard role.allowedTools.contains(toolCall.name) else {
                throw AgentSubagentRunnerError.denied("角色 \(role.displayName) 无权调用 \(toolCall.name)")
            }
            let permission = self.evaluatePermission(for: toolCall, conversation: conversation, state: state)
            if let permission, case .deny(let reason) = permission.effect {
                throw AgentSubagentRunnerError.denied(reason)
            }
            if executionToolKind(toolCall.name) == nil,
               let permission, case .ask = permission.effect {
                let decision = await self.requestSubagentApproval(state: state, conversationID: conversation.id, call: toolCall, role: role)
                self.clearApprovalPresentation(state)
                guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                    if Task.isCancelled || state.isCancellationRequested { throw CancellationError() }
                    throw AgentSubagentRunnerError.denied("用户未批准子代理读取")
                }
            }
            try AgentSubagentPathGuard.validate(
                toolName: toolCall.name,
                argumentsJSON: toolCall.argumentsJSON,
                allowedPaths: request.allowedPaths,
                workspaceRoot: self.store.supportDirectory
            )
            var context = AgentContext(
                projectID: conversation.projectID,
                paperIDs: conversation.paperIDs,
                datasetIDs: conversation.datasetIDs
            )
            context.toolCallID = toolCall.id
            if let kind = executionToolKind(toolCall.name) {
                let execution = try await self.executeResearchOperation(
                    kind: kind, call: toolCall, context: context,
                    conversation: conversation, state: state,
                    initiator: role.displayName
                )
                self.clearApprovalPresentation(state)
                let paths = state.executionArtifactPaths[toolCall.id] ?? []
                for path in paths where !executedArtifactPaths.contains(path) {
                    executedArtifactPaths.append(path)
                }
                if execution.status == .rejected {
                    if Task.isCancelled || state.isCancellationRequested { throw CancellationError() }
                    throw AgentSubagentRunnerError.denied(execution.text)
                }
                guard execution.status == .completed else {
                    throw AgentSubagentRunnerError.executionFailed(execution.text)
                }
                return execution.text
            }
            if AgentCanvasTools.isCanvasTool(toolCall.name) {
                guard ["canvas_describe", "canvas_read_node"].contains(toolCall.name) else {
                    throw AgentSubagentRunnerError.denied("子代理只能只读访问画布")
                }
                return try self.executeCanvasReadTool(call: toolCall)
            }
            let output = try await self.tools.execute(name: toolCall.name, argumentsJSON: toolCall.argumentsJSON, context: context)
            if output.workspaceProposal != nil || output.proposedNote != nil || output.memoryProposal != nil {
                throw AgentSubagentRunnerError.denied("子代理不能直接提交写入提案；请由主会话执行")
            }
            for path in output.artifactPaths where !executedArtifactPaths.contains(path) {
                executedArtifactPaths.append(path)
            }
            return output.content
        }
        for path in executedArtifactPaths where !result.artifactPaths.contains(path) {
            result.artifactPaths.append(path)
        }
        recordEvent(
            AgentRunEvent.Kind.toolCompleted,
            title: "\(role.displayName)已返回",
            detail: "\(result.status.rawValue) · \(result.toolCallCount) 次工具调用",
            status: result.status == .ok ? "success" : "warning",
            to: state, toolCallID: call.id, duration: result.duration, toolName: call.name
        )
        return result.parentMessage()
    }

    private func requestSubagentApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        role: AgentSubagentRole
    ) async -> Bool? {
        let pending = PendingApproval(
            conversationID: conversationID,
            toolCallID: call.id,
            title: "允许\(role.displayName)使用此工具？",
            summary: "子代理发起：\(call.name)。仅本次调用有效；拒绝会返回给子代理，不会终止主任务。",
            action: ResearchApprovalAction(kind: call.name == "search_literature" ? .literatureSearch : .datasetAnalysis, inputSummary: call.name)
        )
        return await waitForApproval(state: state, call: call, pending: pending)
    }

    private func memoryLayer(context: AgentContext) -> AgentMemoryLayer {
        AgentMemoryLayer(
            workspaceRoot: store.supportDirectory,
            missionID: context.missionID,
            writeGate: store.writeGate
        )
    }

    private func currentPlanIndex(for call: ModelWireToolCall, conversation: AgentConversation) -> Int? {
        guard let plan = conversation.plan, call.name != "update_plan" else { return nil }
        if let index = plan.steps.firstIndex(where: { $0.toolCallIDs.contains(call.id) }) {
            return index
        }
        return plan.steps.firstIndex {
            [.pending, .ready, .running, .waitingApproval].contains($0.status)
        }
    }

    private func normalizedObservation(_ text: String, toolName: String) -> String {
        let limit = AgentToolCatalog.resultLimit(for: toolName)
        return AgentObservationBudget.clip(text, limit: limit, toolName: toolName).text
    }

    private func errorKind(for error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let toolError = error as? ResearchToolError {
            switch toolError {
            case .notAuthorized: return "not_authorized"
            case .invalidArguments: return "invalid_arguments"
            case .unknownTool: return "unknown_tool"
            case .executionFailed: return "execution_failed"
            case .pdfUnreadable: return "pdf_unreadable"
            }
        }
        if let modelError = error as? AgentModelError {
            switch modelError {
            case .http(let code, _): return "http_\(code)"
            case .cancelled: return "cancelled"
            case .missingAPIKey: return "missing_api_key"
            case .invalidConfiguration: return "invalid_configuration"
            case .invalidResponse: return "invalid_response"
            }
        }
        let nsError = error as NSError
        return nsError.domain.isEmpty ? "unknown" : "\(nsError.domain).\(nsError.code)"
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

    private static let webSearchPrompt = """
    【全网检索】
    需要通用网页资料、机构信息、标准、新闻或技术资料时，先调用 web_search 获取公开结果；需要阅读正文、操作知网等具体网站时再使用 browser_*。不要以“没有鼠标/不能操作其他网站”为由拒绝检索：搜索、直接打开网址、读取快照、点击和输入都是可用工具。引用必须来自实际工具结果，不得编造 URL 或内容。
    """

    private func makeSystemPrompt(context: AgentContext) -> String {
        let project = store.projects.first { $0.id == context.projectID } ?? store.projects.first
        let base = """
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
        9. exec_command 的 cmd 是单条 shell 命令字符串（例如 "ls -la"），不要传 argv 数组；默认断网、限时 120 秒；不支持 sudo、依赖安装、任意环境变量或访问工作区外文件。不得修改内部 JSON Store；需要保存研究结论时使用 propose_research_note。
        10. 文献检索只返回题录，不会自动下载 PDF；不得修改原始数据或伪造来源 ID。

        当前项目：\(project?.name ?? "未选择")（ID：\(project?.id.uuidString ?? "无")）
        指定论文 ID：\(context.paperIDs.isEmpty ? "项目内可读取文献" : context.paperIDs.map(\.uuidString).joined(separator: ", "))
        指定数据集 ID：\(context.datasetIDs.isEmpty ? "项目内可读取数据集" : context.datasetIDs.map(\.uuidString).joined(separator: ", "))
        """
        // 新旧两条执行链共用：确保 Codex Responses 循环也知道自己能联网和操作网页。
        return base + "\n\n" + Self.webSearchPrompt + "\n\n" + BrowserAgentTools.systemPromptAddendum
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
