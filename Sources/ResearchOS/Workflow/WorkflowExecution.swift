import Foundation
import Observation
import CryptoKit

struct WorkflowExecutionContext {
    var workflow: ResearchWorkflow
    var runID: UUID
    var project: ResearchProject?
    var workspaceStore: WorkspaceStore
    var inputs: [UUID: [String: WorkflowValue]]
    var runtime: AgentRuntime?
    var modelProfile: ModelProfile?
    var modelClient: (any AgentModelClient)?
    var valueStore: WorkflowValueStore
    var attemptID: UUID = UUID()
    var logEvent: @MainActor (UUID, UUID, String) -> Void
    var requestApproval: @MainActor (UUID, UUID, ProposedNote) async -> Bool
    var requestExecutionApproval: @MainActor (UUID, UUID, ResearchApprovalAction, String) async -> Bool = { _, _, _, _ in false }
    var requestCheckpointDecision: @MainActor (WorkflowCheckpointRequest) async -> WorkflowCheckpointDecision? = { _ in nil }
    var recordNodeContext: @MainActor (UUID, AgentContextPacket) -> Void = { _, _ in }
    var recordCheckpointDecision: @MainActor (UUID, WorkflowCheckpointDecision) -> Void = { _, _ in }
    var analysisService: ResearchAnalysisService?
    var executionStore: ResearchExecutionStore?
    var literatureClient: LiteratureSearchClient?
    /// R4 Mission：按节点选择模型；nil 时使用 run 的默认 client。
    var missionClientProvider: (@MainActor (WorkflowNode) async throws -> (any AgentModelClient))?
    /// R4 Mission：任务级授权。返回 true 时不再弹出逐次审批。
    var missionAuthorizer: (@MainActor (ResearchApprovalKind) -> Bool)?
    var missionDirectory: URL?
    var missionTaskID: UUID?
    /// Shared persistent browser for CNKI and other public literature sites.
    var missionBrowserController: MissionBrowserController?
    var missionBrowserApproval: (@MainActor (BrowserApprovalRequest) async -> Bool?)?
    var missionNetworkForCode = false
    var missionCodeExecutionAllowed = false
    var missionUsageRecorder: (@MainActor (String, Int, Double) -> Void)?
    var executionConstraints: [String] = []

    @MainActor
    func log(_ nodeID: UUID, _ message: String) {
        logEvent(nodeID, attemptID, message)
    }

    func approval(_ nodeID: UUID, _ note: ProposedNote) async -> Bool {
        await requestApproval(nodeID, attemptID, note)
    }

    func executionApproval(_ nodeID: UUID, action: ResearchApprovalAction, summary: String) async -> Bool {
        await requestExecutionApproval(nodeID, attemptID, action, summary)
    }

    func checkpointDecision(_ request: WorkflowCheckpointRequest) async -> WorkflowCheckpointDecision? {
        var request = request
        request.attemptID = attemptID
        return await requestCheckpointDecision(request)
    }
}

private struct WorkflowApprovalRequest {
    let runID: UUID
    let attemptID: UUID
    let approvalID: UUID
    let executionID: UUID?
    let continuation: CheckedContinuation<Bool, Never>
}

private struct CheckpointContinuation {
    let runID: UUID
    let attemptID: UUID
    let continuation: CheckedContinuation<WorkflowCheckpointDecision?, Never>
}

private final class NodeOperationAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: WorkflowValue], Error>?
    private var operationTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var result: Result<[String: WorkflowValue], Error>?

    init(timeout: TimeInterval) {
        timeoutTask = Task { [weak self] in
            let nanoseconds = UInt64(max(1, timeout) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.finish(.failure(WorkflowExecutionError.timedOut(timeout)))
        }
    }

    func run(node: WorkflowNode, executor: any WorkflowNodeExecutor, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                resume(continuation, with: result)
                return
            }
            self.continuation = continuation
            operationTask = Task { @MainActor [weak self] in
                do {
                    let outputs = try await executor.execute(node: node, context: context)
                    self?.finish(.success(outputs))
                } catch {
                    self?.finish(.failure(error))
                }
            }
            lock.unlock()
        }
    }

    func cancelOperation() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ newResult: Result<[String: WorkflowValue], Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = newResult
        let continuation = self.continuation
        self.continuation = nil
        let operation = operationTask
        let timeout = timeoutTask
        operationTask = nil
        timeoutTask = nil
        lock.unlock()

        operation?.cancel()
        timeout?.cancel()
        if let continuation {
            resume(continuation, with: newResult)
        }
    }

    private func resume(
        _ continuation: CheckedContinuation<[String: WorkflowValue], Error>,
        with result: Result<[String: WorkflowValue], Error>
    ) {
        switch result {
        case .success(let outputs):
            continuation.resume(returning: outputs)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

@MainActor
protocol WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue]
}

enum WorkflowExecutionError: LocalizedError {
    case missingInput(String)
    case invalidParameter(String)
    case noProject
    case noModel
    case unsupported(String)
    case rejected
    case approvedNoteTargetMissing
    case invalidApprovedNoteArtifact
    case timedOut(TimeInterval)
    case cancelled
    case checkpointStopped
    case checkpointUnavailable
    case invalidCheckpointMaterial(String)

    var errorDescription: String? {
        switch self {
        case .missingInput(let port): "缺少输入：\(port)"
        case .invalidParameter(let message): "节点参数无效：\(message)"
        case .noProject: "工作流没有可用的研究项目"
        case .noModel: "请先在节点或模型设置中选择可用模型"
        case .unsupported(let kind): "节点 \(kind) 在当前阶段不可执行"
        case .rejected: "用户拒绝了写入，该分支已终止且未写入"
        case .approvedNoteTargetMissing: "用户已批准，但目标项目已不存在；没有写入其他项目"
        case .invalidApprovedNoteArtifact: "已批准的笔记内容无效，未写入项目"
        case .timedOut(let seconds): "节点超过 \(Int(seconds)) 秒超时限制"
        case .cancelled: "运行已取消"
        case .checkpointStopped: "检查点已停止；仅取消对应下游，已完成节点产物保留"
        case .checkpointUnavailable: "检查点等待已失效；请从已完成节点重放"
        case .invalidCheckpointMaterial(let message): "检查点资料无效：\(message)"
        }
    }
}

@MainActor
@Observable
final class WorkflowExecutionViewModel {
    private(set) var run: WorkflowRun?
    private(set) var isRunning = false
    private(set) var validationIssues: [WorkflowValidationIssue] = []
    var pendingApprovals: [PendingApproval] = []
    var pendingApproval: PendingApproval? { pendingApprovals.first }
    /// Mission 已在创建时完成目标授权；运行中不再逐项打断固定研究操作。
    var autoApproveMissionOperations = false
    /// Model profiles for the node inspector's profile picker.
    var modelProfiles: [ModelProfile] { agentStore.snapshot.profiles }

    private let workflowStore: WorkflowStore
    private let workspaceStore: WorkspaceStore
    private let agentStore: AgentStore
    private let registry: WorkflowNodeRegistry
    private let validator: WorkflowValidator
    private var task: Task<Void, Never>?
    var pendingCheckpoints: [WorkflowCheckpointRequest] = []
    var pendingCheckpoint: WorkflowCheckpointRequest? { pendingCheckpoints.first }
    private var approvalContinuations: [UUID: WorkflowApprovalRequest] = [:]
    private var checkpointContinuations: [UUID: CheckpointContinuation] = [:]
    private var activeExecutionIDs: [UUID: UUID] = [:]
    @ObservationIgnored private let executionStore: ResearchExecutionStore
    @ObservationIgnored private let analysisService: ResearchAnalysisService
    @ObservationIgnored private let executionRuntime: any ResearchExecutionOperations
    @ObservationIgnored private let literatureClient: LiteratureSearchClient
    private var nodeTasks: [UUID: Task<(UUID, Result<[String: WorkflowValue], Error>), Never>] = [:]
    var executionRecords: [ResearchExecutionRecord] { executionStore.records }

    func recordDelivery(node: WorkflowNode, runID: UUID, files: [WorkflowFileRef], manifest: WorkflowDeliveryManifest) {
        guard workspaceWritesActive else { return }
        do {
            let recordID = UUID()
            var record = ResearchExecutionRecord(
                id: recordID,
                operation: "report_delivery",
                title: manifest.title,
                inputSummary: "\(manifest.type.displayName) · \(manifest.citationCount) 条引用 · \(manifest.attachments.count) 个附件",
                workflowID: manifest.workflowID,
                nodeID: node.id,
                attemptID: runID.uuidString
            )
            record.status = .succeeded
            record.startedAt = manifest.generatedAt
            record.finishedAt = Date()
            record.duration = 0
            record.artifacts = files.map { file in
                if file.relativePath.contains("/") {
                    return file.relativePath
                }
                return "Artifacts/\(runID.uuidString)/\(file.relativePath)"
            }
            record.log = "交付 ID：\(manifest.deliveryID.uuidString)\n来源运行：\(runID.uuidString)\nmanifest：\(manifest.mainFile)"
            try executionStore.insertCompleted(record)
        } catch {
            // The workflow output and manifest are already durable; failure
            // to update the auxiliary index must not turn delivery into failure.
            workflowStore.lastError = "交付已保存，但产物索引更新失败：\(error.localizedDescription)"
        }
    }

    func executionArtifactURL(relativePath: String) -> URL? {
        try? executionStore.artifactURL(relativePath: relativePath)
    }
    private var cancellationRequestedNodes = Set<UUID>()
    private var activeRunID: UUID?
    private var currentAttempts: [UUID: UUID] = [:]
    private var finishedAttempts = Set<UUID>()

    private var workspaceWritesActive: Bool {
        workflowStore.writeGate?.isActive != false
    }

    private func isCurrentRun(_ runID: UUID) -> Bool {
        workspaceWritesActive && activeRunID == runID
    }

    init(
        workflowStore: WorkflowStore,
        workspaceStore: WorkspaceStore,
        agentStore: AgentStore,
        registry: WorkflowNodeRegistry = .shared,
        executionRuntime: (any ResearchExecutionOperations)? = nil,
        literatureClient: LiteratureSearchClient? = nil
    ) {
        self.workflowStore = workflowStore
        self.workspaceStore = workspaceStore
        self.agentStore = agentStore
        self.registry = registry
        let runtime = executionRuntime ?? ResearchExecutionService()
        self.executionRuntime = runtime
        self.literatureClient = literatureClient ?? LiteratureSearchClient()
        let executions = ResearchExecutionStore(
            root: workspaceStore.supportDirectory,
            paths: workspaceStore.paths,
            writeGate: workspaceStore.writeGate
        )
        executionStore = executions
        analysisService = ResearchAnalysisService(
            workspaceStore: workspaceStore,
            executionStore: executions,
            agentStore: agentStore,
            runner: runtime
        )
        validator = WorkflowValidator(registry: registry, store: workspaceStore)
    }

    func validate(_ workflow: ResearchWorkflow) -> [WorkflowValidationIssue] {
        validate(workflow, allowsInjectedClient: false)
    }

    private func validate(_ workflow: ResearchWorkflow, allowsInjectedClient: Bool) -> [WorkflowValidationIssue] {
        // Mission 可以不绑定项目；它的资料由 Mission 上下文提供，不能因此无法启动。
        var issues = validator.validate(workflow, requiresProject: missionDirectory == nil)
        let hasMissionModelProvider = missionClientProvider != nil
        if workflow.nodes.contains(where: { $0.kind == "agent_analysis" }) {
            for node in workflow.nodes where node.kind == "agent_analysis" {
                let requested = node.parameters["model_profile_id"]?.stringValue ?? ""
                if let id = UUID(uuidString: requested),
                   !agentStore.snapshot.profiles.contains(where: { $0.id == id }) {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "节点指定的模型配置不存在，请重新选择"))
                } else if requested.isEmpty, !allowsInjectedClient, !hasMissionModelProvider {
                    if let profile = agentStore.selectedProfile {
                        if profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            issues.append(WorkflowValidationIssue(nodeID: node.id, message: "所选模型服务尚未填写模型 ID，请在模型设置中补全"))
                        }
                    } else {
                        issues.append(WorkflowValidationIssue(nodeID: node.id, message: "请先在模型设置中选择可用模型"))
                    }
                }
            }
        }
        validationIssues = issues
        return issues
    }

    func run(workflow: ResearchWorkflow, runtime: AgentRuntime?, client: (any AgentModelClient)? = nil) {
        start(
            workflow: workflow,
            previousRun: nil,
            runtime: runtime,
            client: client,
            reason: "手动运行"
        )
    }

    func retryFailedNodes(workflow: ResearchWorkflow? = nil, runtime: AgentRuntime? = nil, client: (any AgentModelClient)? = nil) {
        guard let previous = run else { return }
        let graph = workflow ?? previous.workflowSnapshot
        let targets = previous.nodeStates.compactMap { state -> UUID? in
            switch state.status {
            case .failed, .cancelled, .interrupted: return state.nodeID
            default: return nil
            }
        }
        if !targets.isEmpty,
           WorkflowRerunPlan(workflow: graph, targetNodeIDs: targets, scope: .failedAndDownstream) != nil {
            let merged = targets.flatMap { target in
                WorkflowRerunPlan(workflow: graph, targetNodeID: target, scope: .failedAndDownstream)?.affectedNodeIDs ?? []
            }
            let combined = WorkflowRerunPlan(
                workflow: graph,
                targetNodeIDs: targets,
                scope: .failedAndDownstream,
                affectedOverride: merged
            )
            start(
                workflow: graph,
                previousRun: previous,
                runtime: runtime,
                client: client,
                reason: "重试失败节点及下游",
                rerunPlan: combined
            )
        } else {
            start(
                workflow: graph,
                previousRun: previous,
                runtime: runtime,
                client: client,
                reason: "重试失败节点及下游"
            )
        }
    }

    /// Failure retry with an explicit confirmation impact set. The caller is
    /// responsible for presenting the plan; this method never executes when a
    /// run is already active.
    func retry(plan: WorkflowRerunPlan, workflow: ResearchWorkflow? = nil, runtime: AgentRuntime?, client: (any AgentModelClient)? = nil) {
        guard let previous = run else { return }
        start(
            workflow: workflow ?? previous.workflowSnapshot,
            previousRun: previous,
            runtime: runtime,
            client: client,
            reason: "重跑计划：\(plan.scope.rawValue)",
            rerunPlan: plan
        )
    }

    func rerunNode(_ nodeID: UUID, downstream: Bool, workflow: ResearchWorkflow? = nil, runtime: AgentRuntime?, client: (any AgentModelClient)? = nil) -> WorkflowRerunPlan? {
        let graph = workflow ?? run?.workflowSnapshot
        guard let graph,
              let plan = WorkflowRerunPlan(
                workflow: graph,
                targetNodeID: nodeID,
                scope: downstream ? .downstream : .nodeOnly
              ) else { return nil }
        retry(plan: plan, workflow: graph, runtime: runtime, client: client)
        return plan
    }

    /// Creates a new run linked to the interrupted/failed attempt. This is a
    /// replay from durable node outputs, not restoration of a live process.
    @discardableResult
    func resume(from historicalRunID: UUID, workflow: ResearchWorkflow? = nil, runtime: AgentRuntime? = nil, client: (any AgentModelClient)? = nil) throws -> UUID {
        let previous = try workflowStore.loadRun(id: historicalRunID)
        let assessment = WorkflowResumeAssessment.assess(run: previous)
        guard assessment.canResume else { throw WorkflowResumeError.notResumable(assessment.reason ?? "当前运行不可续跑") }
        guard !isRunning else { throw WorkflowResumeError.runActive }
        let newID = UUID()
        start(
            workflow: workflow ?? previous.workflowSnapshot,
            previousRun: previous,
            runtime: runtime,
            client: client,
            replayReason: "从检查点创建关联的新运行：已验证的成功输出可复用，未完成检查点需重新确认。",
            reason: "resume",
            newRunID: newID
        )
        guard let startedID = run?.id, startedID == newID, isRunning else { throw WorkflowResumeError.runActive }
        return startedID
    }

    func canResume(_ run: WorkflowRun) -> Bool {
        !isRunning && WorkflowResumeAssessment.assess(run: run).canResume
    }

    func replay(from historicalRunID: UUID, workflow: ResearchWorkflow? = nil, runtime: AgentRuntime? = nil, client: (any AgentModelClient)? = nil) throws {
        let previous = try workflowStore.loadRun(id: historicalRunID)
        guard previous.status == .interrupted || previous.status == .cancelled || previous.status == .failed else { return }
        start(
            workflow: workflow ?? previous.workflowSnapshot,
            previousRun: previous,
            runtime: runtime,
            client: client,
            replayReason: "从已完成节点重放：这是新的执行尝试，不是恢复原进程内模型流或检查点等待。",
            reason: "replay"
        )
    }

    private func start(
        workflow: ResearchWorkflow,
        previousRun: WorkflowRun?,
        runtime: AgentRuntime?,
        client: (any AgentModelClient)?,
        replayReason: String? = nil,
        reason: String? = nil,
        newRunID: UUID = UUID(),
        rerunPlan: WorkflowRerunPlan? = nil
    ) {
        guard !isRunning else { return }
        let issues = validate(workflow, allowsInjectedClient: client != nil)
        guard issues.isEmpty else { return }
        guard workflowStore.claimWorkflow(workflow.id, runID: newRunID) else { return }

        let rootID = previousRun?.rootRunID ?? previousRun?.id
        let run = WorkflowRun(
            id: newRunID,
            workflow: workflow,
            parentRunID: previousRun?.id,
            rootRunID: rootID,
            reason: reason,
            affectedNodeIDs: rerunPlan?.affectedNodeIDs ?? []
        )
        self.run = run
        activeRunID = run.id
        currentAttempts.removeAll()
        finishedAttempts.removeAll()
        activeExecutionIDs.removeAll()
        cancellationRequestedNodes.removeAll()
        isRunning = true
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.workflowStore.releaseWorkflow(workflow.id, runID: run.id) }
            await execute(
                run: run,
                workflow: workflow,
                previousRun: previousRun,
                runtime: runtime,
                client: client,
                replayReason: replayReason,
                rerunPlan: rerunPlan
            )
            isRunning = false
        }
    }

    func cancel() {
        if var current = run, current.id == activeRunID {
            let completed = current.nodeStates.filter { $0.status == .succeeded }
            let paths = completed.flatMap { state -> [String] in
                state.outputs.values.compactMap { value in
                    guard case .fileRefs(let files) = value.payload else { return [String]() }
                    return files.map(\.relativePath)
                }.flatMap { $0 }
            }
            current.events.append(WorkflowRunEvent(
                kind: "stop_requested",
                runID: current.id,
                parentRunID: current.parentRunID,
                nodeIDs: completed.map(\.nodeID),
                relativePaths: Array(Set(paths)).sorted(),
                detail: "用户请求停止；已完成节点和文件保留，不执行清理"
            ))
            run = current
            workflowStore.recordRun(current)
        }
        task?.cancel()
        cancellationRequestedNodes.formUnion(nodeTasks.keys)
        cancellationRequestedNodes.formUnion(approvalContinuations.keys)
        nodeTasks.values.forEach { $0.cancel() }
        for executionID in activeExecutionIDs.values {
            markExecutionCancelled(executionID, reason: "工作流已取消，操作未继续")
        }
        activeExecutionIDs.removeAll()
        for (_, request) in approvalContinuations {
            request.continuation.resume(returning: false)
        }
        approvalContinuations.removeAll()
        pendingApprovals.removeAll()
        for (_, request) in checkpointContinuations {
            request.continuation.resume(returning: nil)
        }
        checkpointContinuations.removeAll()
        pendingCheckpoints.removeAll()
    }

    /// Stops the current process attempt and persists an honest interrupted
    /// terminal state before the workspace write gate is suspended.
    func interruptForWorkspaceSwitch() {
        task?.cancel()
        nodeTasks.values.forEach { $0.cancel() }
        for (_, request) in approvalContinuations {
            request.continuation.resume(returning: false)
        }
        approvalContinuations.removeAll()
        pendingApprovals.removeAll()
        for (_, request) in checkpointContinuations {
            request.continuation.resume(returning: nil)
        }
        checkpointContinuations.removeAll()
        pendingCheckpoints.removeAll()
        if var current = run, current.id == activeRunID {
            current.status = .interrupted
            current.error = "工作区切换中断了本次执行；可从已完成节点创建新的重放尝试。"
            current.finishedAt = Date()
            for index in current.nodeStates.indices {
                switch current.nodeStates[index].status {
                case .running, .queued, .awaitingApproval, .awaitingCheckpoint:
                    current.nodeStates[index].status = .interrupted
                    current.nodeStates[index].detail = "已随工作区切换中断"
                    current.nodeStates[index].finishedAt = Date()
                default:
                    break
                }
            }
            run = current
            workflowStore.recordRun(current)
        }
        activeRunID = nil
    }

    func cancelNode(_ nodeID: UUID) {
        cancellationRequestedNodes.insert(nodeID)
        if let request = approvalContinuations[nodeID] {
            resolveApproval(
                runID: request.runID, attemptID: request.attemptID,
                nodeID: nodeID, approved: false
            )
        }
        if let request = checkpointContinuations[nodeID] {
            resolveCheckpoint(
                runID: request.runID,
                nodeID: nodeID,
                attemptID: request.attemptID,
                decision: WorkflowCheckpointDecision(
                    runID: request.runID,
                    nodeID: nodeID,
                    attemptID: request.attemptID,
                    stopped: true
                )
            )
        }
        if let executionID = activeExecutionIDs[nodeID] {
            markExecutionCancelled(executionID, reason: "节点已取消，操作未继续")
            activeExecutionIDs.removeValue(forKey: nodeID)
        }
        nodeTasks[nodeID]?.cancel()
    }

    private func markExecutionCancelled(_ id: UUID, reason: String) {
        guard let status = executionStore.record(id: id)?.status,
              !status.isTerminal else { return }
        try? executionStore.cancel(id: id, reason: reason)
        if workspaceWritesActive {
            agentStore.record("research_execution_cancelled", detail: id.uuidString)
        }
    }

    private func markExecutionTimedOut(_ id: UUID) {
        guard let status = executionStore.record(id: id)?.status,
              !status.isTerminal else { return }
        let reason = "节点超过时限，已停止等待；若进程已启动，将终止其进程组"
        try? executionStore.timeout(id: id, reason: reason)
        if workspaceWritesActive {
            agentStore.record("research_execution_timed_out", detail: id.uuidString)
        }
    }

    private func isCancellationRequested(runID: UUID, nodeID: UUID) -> Bool {
        activeRunID == runID && (task?.isCancelled == true || cancellationRequestedNodes.contains(nodeID))
    }

    func resolveApproval(
        nodeID: UUID? = nil,
        approvalID: UUID? = nil,
        executionID: UUID? = nil,
        approved: Bool
    ) {
        let targetID = nodeID ?? pendingApprovals.first.flatMap { UUID(uuidString: $0.toolCallID) }
        guard let targetID, let request = approvalContinuations[targetID] else { return }
        if request.executionID != nil {
            // Execution cards are single-use and attempt-specific. A stale
            // card must never approve a retried node's changed inputs.
            guard let approvalID, approvalID == request.approvalID,
                  let executionID, executionID == request.executionID else { return }
        } else if let approvalID, approvalID != request.approvalID {
            return
        }
        resolveApproval(runID: request.runID, attemptID: request.attemptID, nodeID: targetID, approved: approved)
    }

    private func resolveApproval(runID: UUID, attemptID: UUID, nodeID: UUID, approved: Bool) {
        guard let request = approvalContinuations[nodeID],
              request.runID == runID,
              request.attemptID == attemptID else { return }
        approvalContinuations.removeValue(forKey: nodeID)
        pendingApprovals.removeAll { $0.id == request.approvalID }
        request.continuation.resume(returning: approved)
    }

    func resolveCheckpoint(nodeID: UUID, decision: WorkflowCheckpointDecision) {
        resolveCheckpoint(
            runID: decision.runID,
            nodeID: nodeID,
            attemptID: decision.attemptID,
            decision: decision
        )
    }

    private func resolveCheckpoint(
        runID: UUID,
        nodeID: UUID,
        attemptID: UUID,
        decision: WorkflowCheckpointDecision
    ) {
        guard let request = checkpointContinuations[nodeID],
              request.runID == runID,
              request.attemptID == attemptID,
              activeRunID == runID else { return }
        checkpointContinuations.removeValue(forKey: nodeID)
        pendingCheckpoints.removeAll { $0.nodeID == nodeID && $0.runID == runID }
        if var current = run, current.id == runID, var state = current.state(for: nodeID) {
            state.checkpoint?.decision = decision
            state.checkpoint?.updatedAt = Date()
            current.upsert(state)
            run = current
            workflowStore.recordRun(current)
        }
        request.continuation.resume(returning: decision)
    }

    private func requestCheckpoint(
        runID: UUID,
        attemptID: UUID,
        node: WorkflowNode,
        prompt: String,
        upstreamSummary: String,
        allowedKinds: [WorkflowCheckpointMaterialKind]
    ) async -> WorkflowCheckpointDecision? {
        await withCheckedContinuation { continuation in
            let request = WorkflowCheckpointRequest(
                runID: runID,
                nodeID: node.id,
                attemptID: attemptID,
                title: node.title,
                prompt: prompt,
                upstreamSummary: upstreamSummary,
                allowedMaterialKinds: allowedKinds,
                projectID: run?.projectID
            )
            checkpointContinuations[node.id] = CheckpointContinuation(
                runID: runID,
                attemptID: attemptID,
                continuation: continuation
            )
            pendingCheckpoints.append(request)
            if var current = run, current.id == runID {
                var state = current.state(for: node.id) ?? WorkflowNodeRunState(nodeID: node.id)
                state.status = .awaitingCheckpoint
                state.detail = "等待补充资料或确认后继续"
                state.finishedAt = nil
                state.checkpoint = WorkflowCheckpointRecord(
                    prompt: prompt,
                    upstreamSummary: upstreamSummary,
                    allowedMaterialKinds: allowedKinds
                )
                current.upsert(state)
                run = current
                workflowStore.recordRun(current)
            }
        }
    }

    private func execute(
        run initialRun: WorkflowRun,
        workflow: ResearchWorkflow,
        previousRun: WorkflowRun?,
        runtime: AgentRuntime?,
        client: (any AgentModelClient)?,
        replayReason: String? = nil,
        rerunPlan: WorkflowRerunPlan? = nil
    ) async {
        var run = initialRun
        guard workspaceWritesActive else {
            isRunning = false
            return
        }
        run.status = .running
        run.nodeStates = workflow.nodes.map { WorkflowNodeRunState(nodeID: $0.id, status: .queued) }
        if let replayReason {
            run.error = replayReason
        }
        let executionPlan = try? WorkflowExecutionPlan.compile(workflow: workflow)
        if let executionPlan {
            run.events.append(WorkflowRunEvent(
                kind: previousRun == nil ? "run_started" : "run_continued",
                runID: run.id,
                parentRunID: run.parentRunID,
                nodeIDs: rerunPlan?.affectedNodeIDs ?? [],
                detail: previousRun == nil ? "开始运行" : "从历史运行创建新尝试；仅复用校验通过的成功输出"
            ))
            if !executionPlan.constraintsByNode.isEmpty {
                run.events.append(WorkflowRunEvent(
                    kind: "constraints_applied",
                    runID: run.id,
                    nodeIDs: Array(executionPlan.constraintsByNode.keys),
                    detail: "已启用 \(executionPlan.constraintsByNode.values.reduce(0) { $0 + $1.count }) 条注释执行约束"
                ))
            }
        } else {
            run.status = .failed
            run.error = WorkflowExecutionPlanError.cycle.localizedDescription
            run.finishedAt = Date()
            self.run = run
            workflowStore.recordRun(run)
            isRunning = false
            return
        }
        self.run = run
        workflowStore.recordRun(run)

        let valueStore: WorkflowValueStore
        do {
            valueStore = WorkflowValueStore(
                directory: try workflowStore.runDirectory(for: run.id),
                writeGate: workflowStore.writeGate
            )
        } catch WorkspaceStoreError.inactive {
            run.status = .cancelled
            run.error = "工作区已切换，旧运行已停止"
            run.finishedAt = Date()
            self.run = run
            isRunning = false
            return
        } catch {
            run.status = .failed
            run.error = "运行目录不可用：\(error.localizedDescription)"
            run.finishedAt = Date()
            self.run = run
            workflowStore.recordRun(run)
            agentStore.record("workflow_run_failed", detail: run.error ?? "运行目录不可用", approved: false)
            isRunning = false
            return
        }
        let compiledPlan = (try? WorkflowExecutionPlan.compile(workflow: workflow))!
        let levels: [[WorkflowNode]] = compiledPlan.levels.compactMap { ids in
            let nodes = ids.compactMap { workflow.node($0) }
            return nodes.isEmpty ? nil : nodes
        }
        var values: [UUID: [String: WorkflowValue]] = [:]
        var failedNodes = Set<UUID>()
        var skippedNodes = Set<UUID>()
        var conditionSkippedNodes = Set<UUID>()
        var cancelledNodes = Set<UUID>()
        var checkpointStoppedNodes = Set<UUID>()
        var recomputedNodes = Set<UUID>()
        var cancelled = false
        var stopScheduling = false
        let affectedIDs = Set(rerunPlan?.affectedNodeIDs ?? [])
        let isScopedRerun = rerunPlan != nil
        var invalidatedOutOfScope = Set<UUID>()
        var blockedByScope = Set<UUID>()
        if isScopedRerun, let previousRun {
            for node in workflow.nodes where !affectedIDs.contains(node.id) {
                if let previous = previousRun.state(for: node.id) {
                    var preserved = previous
                    preserved.preservedOutOfScope = true
                    preserved.cacheHit = false
                    preserved.detail = "沿用原运行结果（不在本次重跑范围）"
                    run.upsert(preserved)
                    if previous.status == .succeeded {
                        values[node.id] = previous.outputs
                    }
                } else {
                    update(node: node.id, in: &run, status: .skipped, detail: "不在本次重跑范围；原运行无可用状态", finished: true)
                }
            }

            var upstreamClosure = Set<UUID>()
            var stack = Array(affectedIDs)
            while let current = stack.popLast() {
                for predecessor in compiledPlan.predecessors(of: current) where !affectedIDs.contains(predecessor) {
                    if upstreamClosure.insert(predecessor).inserted { stack.append(predecessor) }
                }
            }
            for node in levels.flatMap({ $0 }) where upstreamClosure.contains(node.id) {
                guard node.kind != "note_approval", node.kind != "report_output" else {
                    invalidatedOutOfScope.insert(node.id)
                    continue
                }
                guard let previous = previousRun.state(for: node.id), previous.status == .succeeded else { continue }
                let profile = profile(for: node)
                let valid = await cacheIsValid(
                    node: node,
                    workflow: workflow,
                    previousRun: previousRun,
                    values: values,
                    profile: profile,
                    recomputedNodes: recomputedNodes
                )
                let ancestorsValid = !compiledPlan.predecessors(of: node.id).contains { invalidatedOutOfScope.contains($0) }
                if valid && ancestorsValid {
                    let reused = restamp(previous.outputs, runID: run.id, nodeID: node.id)
                    values[node.id] = reused
                    var cached = previous
                    cached.outputs = reused
                    cached.cacheHit = true
                    cached.preservedOutOfScope = true
                    cached.outputOriginRunID = previous.outputOriginRunID ?? previousRun.id
                    cached.detail = "上游缓存有效 · 未重新执行"
                    run.upsert(cached)
                } else {
                    invalidatedOutOfScope.insert(node.id)
                    recomputedNodes.insert(node.id)
                    var invalid = previous
                    invalid.cacheHit = false
                    invalid.detail = "上游配置或输入已失效，但不在本次重跑范围；请扩大重跑范围"
                    run.upsert(invalid)
                }
            }
            self.run = run
        }

        for level in levels {
            if !isCurrentRun(run.id) {
                cancelled = true
                break
            }
            if stopScheduling {
                for node in level where run.state(for: node.id)?.status == .queued {
                    skip(node.id, detail: "上游节点采用停止策略，未继续调度", run: &run, skipped: &skippedNodes)
                }
                continue
            }
            for chunk in stride(from: 0, to: level.count, by: 2) {
                if Task.isCancelled || !isCurrentRun(run.id) { cancelled = true; break }
                if stopScheduling { break }
                let batch = Array(level[chunk..<min(chunk + 2, level.count)])
                let executable = batch.filter { node in
                    if isScopedRerun && !affectedIDs.contains(node.id) { return false }
                    let predecessors = compiledPlan.predecessors(of: node.id)
                    if isScopedRerun {
                        let unavailableOutOfScope = predecessors.contains { predecessor in
                            guard !affectedIDs.contains(predecessor) else { return false }
                            return invalidatedOutOfScope.contains(predecessor)
                                || previousRun?.state(for: predecessor)?.status != .succeeded
                        }
                        if unavailableOutOfScope {
                            skip(node.id, detail: "范围外上游缺失或已失效；请把该上游加入重跑范围，未执行此节点", run: &run, skipped: &skippedNodes)
                            blockedByScope.insert(node.id)
                            return false
                        }
                    }
                    if predecessors.contains(where: { cancelledNodes.contains($0) }) {
                        skip(node.id, detail: "上游节点已取消", run: &run, skipped: &skippedNodes)
                        return false
                    }
                    if predecessors.contains(where: { checkpointStoppedNodes.contains($0) }) {
                        skip(node.id, detail: "上游检查点已停止，仅取消该分支", run: &run, skipped: &skippedNodes)
                        return false
                    }
                    if predecessors.contains(where: { failedNodes.contains($0) }) {
                        skip(node.id, detail: "上游节点失败", run: &run, skipped: &skippedNodes)
                        return false
                    }
                    if predecessors.contains(where: { skippedNodes.contains($0) }) {
                        skip(node.id, detail: "条件分支未选中或上游已跳过", run: &run, skipped: &skippedNodes)
                        if predecessors.contains(where: { conditionSkippedNodes.contains($0) }) {
                            conditionSkippedNodes.insert(node.id)
                        }
                        return false
                    }
                    if stopScheduling || predecessors.contains(where: { failedNodes.contains($0) && WorkflowNodePolicy.stopsSchedulingAfterFailure(workflow.node($0) ?? node) }) {
                        skip(node.id, detail: "上游节点失败策略为停止后续调度", run: &run, skipped: &skippedNodes)
                        return false
                    }
                    for edge in workflow.edges where edge.targetNodeID == node.id {
                        guard let source = workflow.node(edge.sourceNodeID), source.kind == "condition",
                              let branch = values[source.id]?["branch"]?.payload.textContent else { continue }
                        if branch != edge.sourcePortID {
                            skip(node.id, detail: "条件 \(branch) 未选择 \(edge.sourcePortID) 分支", run: &run, skipped: &skippedNodes)
                            conditionSkippedNodes.insert(node.id)
                            return false
                        }
                    }
                    return true
                }

                await withTaskGroup(of: (UUID, Result<[String: WorkflowValue], Error>).self) { group in
                    for node in executable {
                        let upstream = upstreamValues(for: node, workflow: workflow, values: values)
                        let profile = profile(for: node)
                        let cacheKey = await computeCacheKey(node: node, workflow: workflow, values: values, profile: profile)
                        if let previousRun,
                           let previous = previousRun.state(for: node.id),
                           previous.status == .succeeded,
                           (!isScopedRerun || !affectedIDs.contains(node.id)),
                           !invalidatedOutOfScope.contains(node.id),
                           node.kind != "note_approval",
                           node.kind != "report_output",
                           await cacheIsValid(
                               node: node,
                               workflow: workflow,
                               previousRun: previousRun,
                               values: values,
                               profile: profile,
                               recomputedNodes: recomputedNodes
                           ) {
                            let reused = restamp(previous.outputs, runID: run.id, nodeID: node.id)
                            values[node.id] = reused
                            var cached = previous
                            cached.inputs = recordInputs(upstream, nodeID: node.id)
                            cached.outputs = reused
                            cached.cacheHit = true
                            cached.preservedOutOfScope = false
                            cached.outputOriginRunID = previous.outputOriginRunID ?? previousRun.id
                            cached.cacheKey = cacheKey
                            cached.detail = "缓存命中 · 未重新执行"
                            cached.finishedAt = Date()
                            run.upsert(cached)
                            continue
                        }
                        let attemptID = UUID()
                        currentAttempts[node.id] = attemptID
                        let context = WorkflowExecutionContext(
                            workflow: workflow,
                            runID: run.id,
                            project: workspaceStore.projects.first { $0.id == workflow.projectID },
                            workspaceStore: workspaceStore,
                            inputs: upstream,
                            runtime: runtime,
                            modelProfile: profile,
                            modelClient: client,
                            valueStore: valueStore,
                            attemptID: attemptID,
                            logEvent: { [weak self] nodeID, callbackAttemptID, message in
                                self?.appendLog(runID: run.id, attemptID: callbackAttemptID, nodeID: nodeID, message: message)
                            },
                            requestApproval: { [weak self] nodeID, callbackAttemptID, note in
                                await self?.requestApproval(runID: run.id, attemptID: callbackAttemptID, nodeID: nodeID, note: note) ?? false
                            },
                            requestExecutionApproval: { [weak self] nodeID, callbackAttemptID, action, summary in
                                await self?.requestExecutionApproval(runID: run.id, attemptID: callbackAttemptID, nodeID: nodeID, action: action, summary: summary) ?? false
                            },
                            requestCheckpointDecision: { [weak self] request in
                                await self?.requestCheckpoint(
                                    runID: request.runID,
                                    attemptID: request.attemptID,
                                    node: node,
                                    prompt: request.prompt,
                                    upstreamSummary: request.upstreamSummary,
                                    allowedKinds: request.allowedMaterialKinds
                                )
                            },
                            recordNodeContext: { [weak self] nodeID, packet in
                                self?.recordNodeContext(runID: run.id, nodeID: nodeID, packet: packet)
                            },
                            recordCheckpointDecision: { [weak self] nodeID, decision in
                                self?.recordCheckpointDecision(runID: run.id, nodeID: nodeID, decision: decision)
                            },
                            analysisService: analysisService,
                            executionStore: executionStore,
                            literatureClient: literatureClient,
                            missionClientProvider: missionClientProvider,
                            missionAuthorizer: missionAuthorization,
                            missionDirectory: missionDirectory,
                            missionBrowserController: missionBrowserController,
                            missionBrowserApproval: missionBrowserApproval,
                            missionNetworkForCode: missionNetworkForCode,
                            missionCodeExecutionAllowed: missionCodeExecutionAllowed,
                            executionConstraints: compiledPlan.constraints(for: node.id)
                        )
                        update(node: node.id, in: &run, status: .running, detail: "执行中", started: true)
                        recordInputs(upstream, nodeID: node.id, run: &run)
                        if var state = run.state(for: node.id) {
                            state.cacheHit = false
                            state.cacheKey = cacheKey
                            state.preservedOutOfScope = false
                            run.upsert(state)
                        }
                        self.run = run
                        let executor = registry.executor(for: node.kind) ?? ResearchNodes.makeExecutor(kind: node.kind)
                        let child = Task { () -> (UUID, Result<[String: WorkflowValue], Error>) in
                            do {
                                guard let executor else { throw WorkflowExecutionError.unsupported(node.kind) }
                                let timeout = node.kind == "checkpoint" ? 86_400 : WorkflowNodePolicy.timeout(node)
                                let outputs = try await Self.executeWithPolicy(
                                    node: node,
                                    executor: executor,
                                    context: context,
                                    timeout: timeout,
                                    retries: WorkflowNodePolicy.retries(node),
                                    onAttempt: { newAttemptID in
                                        self.currentAttempts[node.id] = newAttemptID
                                    },
                                    onAttemptFinished: { finishedID in
                                        self.finishAttempt(runID: run.id, attemptID: finishedID, nodeID: node.id)
                                    },
                                    isCancellationRequested: { [weak self] in
                                        self?.cancellationRequestedNodes.contains(node.id) ?? false
                                    },
                                    onTimeout: { [weak self] timedOutAttemptID in
                                        self?.appendLog(runID: run.id, attemptID: timedOutAttemptID, nodeID: node.id, message: "已超过 \(Int(timeout)) 秒；停止等待并清理审批，若执行器忽略取消则其后台任务可能仍未结束")
                                        if let executionID = self?.activeExecutionIDs[node.id] {
                                            self?.markExecutionTimedOut(executionID)
                                            self?.activeExecutionIDs.removeValue(forKey: node.id)
                                        }
                                        self?.resolveApproval(runID: run.id, attemptID: timedOutAttemptID, nodeID: node.id, approved: false)
                                    }
                                )
                                return (node.id, .success(outputs))
                            } catch {
                                return (node.id, .failure(error))
                            }
                        }
                        nodeTasks[node.id] = child
                        group.addTask { await child.value }
                    }
                    for await result in group {
                        guard isCurrentRun(run.id) else {
                            cancelled = true
                            continue
                        }
                        run = self.run ?? run
                        recomputedNodes.insert(result.0)
                        consume(result: result, run: &run, values: &values, failed: &failedNodes, cancelled: &cancelledNodes)
                        if case .failure(WorkflowExecutionError.checkpointStopped) = result.1 {
                            checkpointStoppedNodes.insert(result.0)
                            failedNodes.remove(result.0)
                            cancelledNodes.remove(result.0)
                        }
                        self.run = run
                        if let node = executable.first(where: { $0.id == result.0 }),
                           node.kind == "report_output",
                           let state = run.state(for: node.id),
                           state.status == .succeeded,
                           let manifestText = state.outputs["manifest"]?.payload.textContent,
                           let manifestData = manifestText.data(using: .utf8),
                           let manifest = try? WorkflowJSON.makeDecoder().decode(WorkflowDeliveryManifest.self, from: manifestData) {
                            let deliveryFiles: [WorkflowFileRef]
                            if case .fileRefs(let refs)? = state.outputs["file"]?.payload {
                                deliveryFiles = refs
                            } else {
                                deliveryFiles = []
                            }
                            recordDelivery(node: node, runID: run.id, files: deliveryFiles, manifest: manifest)
                        }
                        if let node = executable.first(where: { $0.id == result.0 }),
                           node.kind == "note_approval",
                           run.state(for: node.id)?.status == .succeeded {
                            do {
                                try persistApprovedNoteIfNeeded(node: node, run: &run, values: values)
                            } catch WorkspaceStoreError.inactive {
                                cancelled = true
                            } catch {
                                failedNodes.insert(node.id)
                                update(
                                    node: node.id,
                                    in: &run,
                                    status: .failed,
                                    detail: error.localizedDescription,
                                    finished: true,
                                    error: error.localizedDescription
                                )
                                agentStore.record("workflow_note_write_failed", detail: "\(node.title) | \(error.localizedDescription)", approved: true)
                            }
                            syncLogs(from: &run)
                            self.run = run
                            if workspaceWritesActive {
                                workflowStore.recordRun(run)
                            }
                        }
                    }
                }

                for node in executable {
                    nodeTasks.removeValue(forKey: node.id)
                }
                if executable.contains(where: { failedNodes.contains($0.id) && WorkflowNodePolicy.stopsSchedulingAfterFailure($0) }) {
                    stopScheduling = true
                }
                syncLogs(from: &run)
                self.run = run
                workflowStore.recordRun(run)
            }
            if cancelled || Task.isCancelled { cancelled = true; break }
        }

        if cancelled || Task.isCancelled || !cancelledNodes.subtracting(checkpointStoppedNodes).isEmpty {
            run.status = .cancelled
            run.error = cancelledNodes.isEmpty
                ? "运行已取消，已保留完成节点的输出"
                : "部分节点已停止，下游已跳过；已完成结果已保留"
            for node in workflow.nodes where run.state(for: node.id)?.status == .running || run.state(for: node.id)?.status == .queued {
                update(node: node.id, in: &run, status: .cancelled, detail: "已取消", finished: true)
            }
        } else if !checkpointStoppedNodes.isEmpty && failedNodes.isEmpty {
            run.status = .cancelled
            run.error = "检查点已停止；对应下游已跳过，其他已完成节点与产物已保留"
        } else if !blockedByScope.isEmpty {
            run.status = .failed
            run.error = "范围外上游缺失或已失效；未执行 \(blockedByScope.count) 个目标节点，请扩大重跑范围"
        } else if failedNodes.isEmpty && skippedNodes == conditionSkippedNodes {
            run.status = .succeeded
            if isScopedRerun {
                let preservedCount = run.nodeStates.filter(\.preservedOutOfScope).count
                run.error = "本次影响范围已完成；另有 \(preservedCount) 个范围外节点沿用原运行结果，未在本轮重新执行。"
            }
        } else {
            run.status = .failed
            run.error = "\(failedNodes.count) 个节点失败；可修复后重跑"
        }
        run.finishedAt = Date()
        guard isCurrentRun(run.id) else {
            isRunning = false
            return
        }
        syncLogs(from: &run)
        self.run = run
        workflowStore.recordRun(run)
    }

    private func recordNodeContext(runID: UUID, nodeID: UUID, packet: AgentContextPacket) {
        guard isCurrentRun(runID), var current = run, current.id == runID else { return }
        if var state = current.state(for: nodeID) {
            state.contextPacket = packet
            current.upsert(state)
            run = current
            workflowStore.recordRun(current)
        }
    }

    private func recordCheckpointDecision(runID: UUID, nodeID: UUID, decision: WorkflowCheckpointDecision) {
        guard isCurrentRun(runID), var current = run, current.id == runID else { return }
        if var state = current.state(for: nodeID) {
            state.checkpoint?.decision = decision
            state.checkpoint?.updatedAt = Date()
            current.upsert(state)
            run = current
            workflowStore.recordRun(current)
        }
    }

    private func profile(for node: WorkflowNode) -> ModelProfile? {
        let requested = node.parameters["model_profile_id"]?.stringValue ?? ""
        if !requested.isEmpty, let id = UUID(uuidString: requested) {
            return agentStore.snapshot.profiles.first { $0.id == id }
        }
        return agentStore.selectedProfile
    }

    private func consume(
        result: (UUID, Result<[String: WorkflowValue], Error>),
        run: inout WorkflowRun,
        values: inout [UUID: [String: WorkflowValue]],
        failed: inout Set<UUID>,
        cancelled cancelledNodes: inout Set<UUID>
    ) {
        let nodeID = result.0
        switch result.1 {
        case .success(let rawOutputs):
            if cancellationRequestedNodes.contains(nodeID) {
                cancelledNodes.insert(nodeID)
                update(node: nodeID, in: &run, status: .cancelled, detail: "已停止；忽略取消后的结果", finished: true)
                return
            }
            let runID = run.id
            var outputs: [String: WorkflowValue] = [:]
            for (portID, rawValue) in rawOutputs {
                var value = rawValue
                value.source = WorkflowValueSource(runID: runID, nodeID: nodeID, portID: portID, date: Date())
                outputs[portID] = value
            }
            values[nodeID] = outputs
            update(node: nodeID, in: &run, status: .succeeded, detail: "完成 · \(outputs.values.first?.summary ?? "无输出")", finished: true)
            if var state = run.state(for: nodeID) {
                state.outputs = outputs
                state.outputOriginRunID = runID
                state.preservedOutOfScope = false
                run.upsert(state)
            }
        case .failure(let error):
            if case WorkflowExecutionError.checkpointStopped = error {
                cancelledNodes.insert(nodeID)
                update(
                    node: nodeID, in: &run, status: .cancelled,
                    detail: "检查点已停止；下游分支跳过，已完成产物保留",
                    finished: true, error: nil
                )
            } else if error is CancellationError || cancellationRequestedNodes.contains(nodeID) {
                cancelledNodes.insert(nodeID)
                update(node: nodeID, in: &run, status: .cancelled, detail: "已停止", finished: true, error: error.localizedDescription)
            } else {
                failed.insert(nodeID)
                update(node: nodeID, in: &run, status: .failed, detail: error.localizedDescription, finished: true, error: error.localizedDescription)
            }
        }
    }

    private func upstreamValues(
        for node: WorkflowNode,
        workflow: ResearchWorkflow,
        values: [UUID: [String: WorkflowValue]]
    ) -> [UUID: [String: WorkflowValue]] {
        let incoming = workflow.edges.filter { $0.targetNodeID == node.id }
        var result: [UUID: [String: WorkflowValue]] = [:]
        for edge in incoming {
            guard let value = values[edge.sourceNodeID]?[edge.sourcePortID] else { continue }
            var outputs = result[edge.sourceNodeID] ?? [:]
            outputs[edge.sourcePortID] = value
            result[edge.sourceNodeID] = outputs
        }
        return result
    }

    private func cacheIsValid(
        node: WorkflowNode,
        workflow: ResearchWorkflow,
        previousRun: WorkflowRun,
        values: [UUID: [String: WorkflowValue]],
        profile: ModelProfile?,
        recomputedNodes: Set<UUID>
    ) async -> Bool {
        guard previousRun.workflowID == workflow.id,
              let previousNode = previousRun.workflowSnapshot.node(node.id),
              previousNode.kind == node.kind,
              previousNode.parameters == node.parameters,
              previousNode.inputs == node.inputs,
              previousNode.outputs == node.outputs else { return false }
        let currentEdges = workflow.edges.filter { $0.targetNodeID == node.id }
        let previousEdges = previousRun.workflowSnapshot.edges.filter { $0.targetNodeID == node.id }
        guard edgeSignatures(currentEdges) == edgeSignatures(previousEdges) else { return false }
        let currentKey = await computeCacheKey(node: node, workflow: workflow, values: values, profile: profile)
        guard let previousKey = previousRun.state(for: node.id)?.cacheKey,
              previousKey == currentKey else { return false }
        for edge in currentEdges {
            guard let source = workflow.node(edge.sourceNodeID),
                  !recomputedNodes.contains(source.id),
                  let previousSource = previousRun.state(for: source.id),
                  previousSource.status == .succeeded,
                  let currentValue = values[source.id]?[edge.sourcePortID],
                  let previousValue = previousSource.outputs[edge.sourcePortID],
                  currentValue.payload == previousValue.payload else { return false }
        }
        return true
    }

    private func computeCacheKey(node: WorkflowNode, workflow: ResearchWorkflow, values: [UUID: [String: WorkflowValue]], profile: ModelProfile?) async -> String {
        var parameters = node.parameters.mapValues { parameter -> String in
            switch parameter {
            case .string(let value): "s:\(value)"
            case .int(let value): "i:\(value)"
            case .double(let value): "d:\(value)"
            case .bool(let value): "b:\(value)"
            case .stringArray(let value): "a:\(value.joined(separator: "\u{1f}"))"
            }
        }
        if node.kind == "chemistry_descriptors",
           let smiles = node.parameters["smiles"]?.stringValue {
            parameters["smiles"] = "s:\(smiles.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        if node.kind == "literature_search" {
            if let query = node.parameters["query"]?.stringValue {
                parameters["query"] = "s:\(query.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            let rows = min(max(node.parameters["max_results"]?.intValue ?? 8, 1), 20)
            parameters["max_results"] = "i:\(rows)"
        }
        let constraints = (try? WorkflowExecutionPlan.compile(workflow: workflow).constraints(for: node.id)) ?? []
        var object: [String: Any] = [
            "kind": node.kind,
            "parameters": parameters,
            "executionConstraints": constraints
        ]
        var inputs: [String: String] = [:]
        for edge in workflow.edges where edge.targetNodeID == node.id {
            let key = "\(edge.sourceNodeID.uuidString).\(edge.sourcePortID)->\(edge.targetPortID)"
            if let value = values[edge.sourceNodeID]?[edge.sourcePortID] {
                let payload = (try? WorkflowJSON.makeEncoder().encode(value.payload)) ?? Data()
                inputs[key] = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
            } else {
                inputs[key] = "missing"
            }
        }
        object["inputs"] = inputs
        object["edgeTopology"] = edgeSignatures(workflow.edges.filter { $0.targetNodeID == node.id })
        if node.kind == "dataset_analysis" || node.kind == "chemistry_descriptors" {
            let operation: ResearchScriptOperation = node.kind == "dataset_analysis" ? .csvAnalysis : .chemistryDescriptors
            let runtime = await executionRuntime.detectRuntime()
            object["execution"] = [
                "operation": operation.rawValue,
                "scriptVersion": operation.version,
                "scriptSHA256": (try? executionRuntime.scriptSHA256(for: operation)) ?? "missing",
                "runtime": runtime.headline
            ]
            if node.kind == "dataset_analysis" {
                let upstreamDataset = values.values.compactMap { outputs -> [UUID]? in
                    guard let value = outputs["dataset"], case .datasetRefs(let ids) = value.payload else { return nil }
                    return ids
                }.flatMap { $0 }.first
                let directID = UUID(uuidString: node.parameters["dataset_id"]?.stringValue ?? "")
                if let id = upstreamDataset ?? directID,
                   let dataset = workspaceStore.datasets.first(where: { $0.id == id }) {
                    let url = workspaceStore.datasetFileURL(dataset)
                    let digest = try? SHA256.hash(data: Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
                    object["datasetSHA256"] = digest ?? "missing"
                    object["datasetID"] = id.uuidString
                }
            }
        }
        if node.kind == "agent_analysis" {
            if let profile {
                object["model"] = [
                    "profileID": profile.id.uuidString,
                    "provider": profile.provider.rawValue,
                    "baseURL": profile.baseURL,
                    "modelID": profile.modelID
                ]
            } else {
                object["model"] = "injected-client"
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func edgeSignatures(_ edges: [WorkflowEdge]) -> [String] {
        edges.map {
            "\($0.sourceNodeID.uuidString):\($0.sourcePortID)->\($0.targetPortID)"
        }.sorted()
    }

    private func restamp(_ outputs: [String: WorkflowValue], runID: UUID, nodeID: UUID) -> [String: WorkflowValue] {
        var restamped: [String: WorkflowValue] = [:]
        for (portID, original) in outputs {
            var value = original
            value.source = WorkflowValueSource(runID: runID, nodeID: nodeID, portID: portID, date: Date())
            restamped[portID] = value
        }
        return restamped
    }

    private func recordInputs(_ upstream: [UUID: [String: WorkflowValue]], nodeID: UUID) -> [String: WorkflowValue] {
        var flattened: [String: WorkflowValue] = [:]
        for (sourceID, outputs) in upstream {
            for (portID, value) in outputs {
                flattened["\(sourceID.uuidString.prefix(8)).\(portID)"] = value
            }
        }
        return flattened
    }

    private func recordInputs(_ upstream: [UUID: [String: WorkflowValue]], nodeID: UUID, run: inout WorkflowRun) {
        guard var state = run.state(for: nodeID) else { return }
        state.inputs = recordInputs(upstream, nodeID: nodeID)
        run.upsert(state)
    }

    private func skip(_ nodeID: UUID, detail: String, run: inout WorkflowRun, skipped: inout Set<UUID>) {
        skipped.insert(nodeID)
        update(node: nodeID, in: &run, status: .skipped, detail: detail, finished: true)
    }

    private func update(
        node: UUID,
        in run: inout WorkflowRun,
        status: WorkflowNodeStatus,
        detail: String,
        started: Bool = false,
        finished: Bool = false,
        error: String? = nil
    ) {
        var state = run.state(for: node) ?? WorkflowNodeRunState(nodeID: node)
        state.status = status
        state.detail = detail
        if started { state.startedAt = Date() }
        if finished { state.finishedAt = Date() }
        if let error { state.error = error }
        run.upsert(state)
    }

    private func isCurrentAttempt(runID: UUID, attemptID: UUID, nodeID: UUID) -> Bool {
        activeRunID == runID && currentAttempts[nodeID] == attemptID && !finishedAttempts.contains(attemptID)
    }

    private func finishAttempt(runID: UUID, attemptID: UUID, nodeID: UUID) {
        finishedAttempts.insert(attemptID)
        if let request = approvalContinuations[nodeID],
           request.runID == runID,
           request.attemptID == attemptID {
            approvalContinuations.removeValue(forKey: nodeID)
            pendingApprovals.removeAll { $0.toolCallID == nodeID.uuidString }
            request.continuation.resume(returning: false)
        }
        guard activeRunID == runID, currentAttempts[nodeID] == attemptID else { return }
        currentAttempts[nodeID] = nil
        activeExecutionIDs[nodeID] = nil
    }

    private func appendLog(runID: UUID, attemptID: UUID, nodeID: UUID, message: String) {
        guard isCurrentRun(runID),
              isCurrentAttempt(runID: runID, attemptID: attemptID, nodeID: nodeID),
              var current = run, current.id == runID else { return }
        var state = current.state(for: nodeID) ?? WorkflowNodeRunState(nodeID: nodeID)
        state.log.append(message)
        current.upsert(state)
        run = current
        self.run = current
    }

    private func syncLogs(from run: inout WorkflowRun) {
        guard let current = self.run, current.id == run.id else { return }
        if current.events.count > run.events.count {
            run.events = current.events
        }
        for state in current.nodeStates where !state.log.isEmpty {
            var destination = run.state(for: state.nodeID) ?? state
            destination.log = state.log
            run.upsert(destination)
        }
    }

    private static func executeWithPolicy(
        node: WorkflowNode,
        executor: any WorkflowNodeExecutor,
        context: WorkflowExecutionContext,
        timeout: TimeInterval,
        retries: Int,
        onAttempt: @escaping @MainActor (UUID) -> Void,
        onAttemptFinished: @escaping @MainActor (UUID) -> Void,
        isCancellationRequested: @escaping @MainActor () -> Bool,
        onTimeout: @escaping @MainActor (UUID) -> Void
    ) async throws -> [String: WorkflowValue] {
        var attempt = 0
        var context = context
        while true {
            context.attemptID = UUID()
            await onAttempt(context.attemptID)
            let operation = NodeOperationAttempt(timeout: timeout)
            let cancellation = Task {
                while !Task.isCancelled {
                    if await isCancellationRequested() || Task.isCancelled {
                        operation.cancelOperation()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if Task.isCancelled {
                    operation.cancelOperation()
                }
            }
            defer { cancellation.cancel() }
            do {
                let outputs = try await operation.run(node: node, executor: executor, context: context)
                await onAttemptFinished(context.attemptID)
                return outputs
            } catch {
                cancellation.cancel()
                if case .timedOut = error as? WorkflowExecutionError {
                    await onTimeout(context.attemptID)
                }
                await onAttemptFinished(context.attemptID)
                let requested = await isCancellationRequested()
                if error is CancellationError || Task.isCancelled || requested {
                    throw error
                }
                if error is WorkflowExecutionError {
                    throw error
                }
                if attempt < retries {
                    attempt += 1
                    let retryAttemptID = UUID()
                    context.attemptID = retryAttemptID
                    await onAttempt(retryAttemptID)
                    context.log(node.id, "第 \(attempt) 次失败后重试：\(error.localizedDescription)")
                    continue
                }
                throw error
            }
        }
    }

    private func requestApproval(runID: UUID, attemptID: UUID, nodeID: UUID, note: ProposedNote) async -> Bool {
        if missionAuthorization?(.note) == true { return true }
        guard isCurrentRun(runID),
              isCurrentAttempt(runID: runID, attemptID: attemptID, nodeID: nodeID),
              !isCancellationRequested(runID: runID, nodeID: nodeID) else { return false }
        return await withCheckedContinuation { continuation in
            guard isCurrentRun(runID),
                  isCurrentAttempt(runID: runID, attemptID: attemptID, nodeID: nodeID),
                  !isCancellationRequested(runID: runID, nodeID: nodeID) else {
                continuation.resume(returning: false)
                return
            }
            let approvalID = UUID()
            let request = WorkflowApprovalRequest(
                runID: runID, attemptID: attemptID, approvalID: approvalID,
                executionID: nil, continuation: continuation
            )
            approvalContinuations[nodeID] = request
            let approval = PendingApproval(
                id: approvalID,
                conversationID: UUID(),
                toolCallID: nodeID.uuidString,
                title: "允许工作流写入研究笔记？",
                summary: "节点将新建《\(note.title)》并追加到项目笔记；本次运行仅批准这一次写入。",
                note: note
            )
            pendingApprovals.append(approval)
            if var current = self.run, current.id == runID {
                update(node: nodeID, in: &current, status: .awaitingApproval, detail: "等待用户批准笔记写入")
                self.run = current
                workflowStore.recordRun(current)
            }
        }
    }

    /// Mission 模式：任务级授权与按节点模型路由。普通工作流为 nil。
    var missionAuthorization: (@MainActor (ResearchApprovalKind) -> Bool)?
    var missionClientProvider: (@MainActor (WorkflowNode) async throws -> (any AgentModelClient))?
    var missionDirectory: URL?
    var missionBrowserController: MissionBrowserController?
    var missionBrowserApproval: (@MainActor (BrowserApprovalRequest) async -> Bool?)?
    var missionNetworkForCode = false
    var missionCodeExecutionAllowed = false

    private func requestExecutionApproval(
        runID: UUID,
        attemptID: UUID,
        nodeID: UUID,
        action: ResearchApprovalAction,
        summary: String
    ) async -> Bool {
        if missionAuthorization?(action.kind) == true { return true }
        guard isCurrentRun(runID),
              isCurrentAttempt(runID: runID, attemptID: attemptID, nodeID: nodeID),
              !isCancellationRequested(runID: runID, nodeID: nodeID) else { return false }
        return await withCheckedContinuation { continuation in
            guard isCurrentRun(runID),
                  isCurrentAttempt(runID: runID, attemptID: attemptID, nodeID: nodeID),
                  !isCancellationRequested(runID: runID, nodeID: nodeID) else {
                continuation.resume(returning: false)
                return
            }
            let approvalID = UUID()
            let request = WorkflowApprovalRequest(
                runID: runID, attemptID: attemptID, approvalID: approvalID,
                executionID: action.executionID, continuation: continuation
            )
            approvalContinuations[nodeID] = request
            if let executionID = action.executionID {
                activeExecutionIDs[nodeID] = executionID
            }
            let approval = PendingApproval(
                id: approvalID,
                conversationID: UUID(),
                toolCallID: nodeID.uuidString,
                title: action.kind == .literatureSearch ? "允许工作流检索文献？" : "允许工作流运行分析？",
                summary: summary,
                note: nil,
                action: action
            )
            pendingApprovals.append(approval)
            if var current = self.run, current.id == runID {
                update(node: nodeID, in: &current, status: .awaitingApproval, detail: "等待用户批准科研操作")
                self.run = current
                workflowStore.recordRun(current)
            }
        }
    }

    private func persistApprovedNoteIfNeeded(node: WorkflowNode, run: inout WorkflowRun, values: [UUID: [String: WorkflowValue]]) throws {
        guard workspaceWritesActive else { throw WorkspaceStoreError.inactive }
        guard let json = values[node.id]?["artifact"]?.payload.textContent,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = object["title"] as? String,
              let content = object["content"] as? String,
              let projectIDString = object["projectID"] as? String,
              let projectID = UUID(uuidString: projectIDString) else {
            throw WorkflowExecutionError.invalidApprovedNoteArtifact
        }
        guard let index = workspaceStore.projects.firstIndex(where: { $0.id == projectID }) else {
            throw WorkflowExecutionError.approvedNoteTargetMissing
        }

        let marker = "<!-- workflow-run:\(run.id.uuidString) node:\(node.id.uuidString) -->"
        if workspaceStore.projects[index].notes.contains(marker) { return }
        let previousNotes = workspaceStore.projects[index].notes
        let previousUpdatedAt = workspaceStore.projects[index].updatedAt
        let artifact = AgentArtifact(title: title, content: content, projectID: projectID)
        workspaceStore.projects[index].notes += "\n\n\(marker)\n## \(title)\n\n\(content)\n"
        workspaceStore.projects[index].updatedAt = Date()
        do {
            try workspaceStore.saveOrThrow()
        } catch {
            workspaceStore.projects[index].notes = previousNotes
            workspaceStore.projects[index].updatedAt = previousUpdatedAt
            throw error
        }
        agentStore.addArtifact(artifact)
        agentStore.record("workflow_note_approved", detail: title, approved: true)
        update(node: node.id, in: &run, status: .succeeded, detail: "已批准并保存一次", finished: true)
    }
}
