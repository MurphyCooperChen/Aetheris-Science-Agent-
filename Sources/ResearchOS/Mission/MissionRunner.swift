import Foundation
import Observation

@MainActor
@Observable
final class MissionRunner {
    private(set) var activeMissionID: UUID?
    private(set) var isPlanning = false
    private(set) var lastError: String?

    let store: MissionStore
    private let workspace: WorkspaceStore
    private let agentStore: AgentStore
    private let workflowStore: WorkflowStore
    private let registry: WorkflowNodeRegistry
    private var execution: WorkflowExecutionViewModel?
    private(set) var browserController = MissionBrowserController()
    var approvalMode = "automatic"
    private var task: Task<Void, Never>?
    private var countedSkillNodeKeys = Set<String>()
    private var browserApprovalDecisions: [UUID: Bool] = [:]
    private var directoryBaselines: [UUID: [String: MissionFileFingerprint]] = [:]
    private var activeTurnIDs: [UUID: UUID?] = [:]
    private var activeRunIDs: [UUID: UUID] = [:]
    private var runArtifactSnapshots: [UUID: [UUID: String]] = [:]
    private let countedSkillStatuses: Set<WorkflowNodeStatus> = [.succeeded, .failed, .skipped, .cancelled, .interrupted]

    var latestNodeContextPacket: AgentContextPacket? {
        guard let run = execution?.run else { return nil }
        if let running = run.nodeStates.first(where: { $0.status == .running && $0.contextPacket != nil })?.contextPacket {
            return running
        }
        return run.nodeStates.compactMap(\.contextPacket).last
    }

    init(store: MissionStore, workspace: WorkspaceStore, agentStore: AgentStore, workflowStore: WorkflowStore, registry: WorkflowNodeRegistry? = nil) {
        self.store = store
        self.workspace = workspace
        self.agentStore = agentStore
        self.workflowStore = workflowStore
        let resolved = registry ?? WorkflowNodeRegistry()
        MissionNodes.register(on: resolved)
        self.registry = resolved
    }

    func run(missionID: UUID) {
        guard var mission = store.mission(id: missionID) else { return }
        activeMissionID = missionID
        lastError = nil
        let missionRunID = UUID()
        activeRunIDs[missionID] = missionRunID
        mission.lastRunID = missionRunID
        mission.lastResultMessageID = nil
        mission.status = .running
        store.upsert(mission)
        if let directory = try? store.directory(for: mission) {
            let snapshots = MissionArtifactVersioning.beginRunSnapshots(
                mission: &mission,
                directory: directory,
                runID: missionRunID
            )
            runArtifactSnapshots[missionID] = snapshots
            store.upsert(mission)
            directoryBaselines[missionID] = MissionArtifactLibrary.snapshot(directory: directory)
            let conversation = mission.conversationID.flatMap { id in
                agentStore.snapshot.conversations.first { $0.id == id }
            }
            activeTurnIDs[missionID] = conversation.flatMap { MissionArtifactLibrary.latestTurnID(in: $0.messages) }
            MissionMemory.update(mission: mission, directory: directory)
        }
        store.appendEvent("mission_started", title: "任务启动", detail: mission.question, taskID: nil, to: missionID)

        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            if mission.tasks.isEmpty {
                await self.plan(&mission)
            }
            guard !Task.isCancelled, var current = self.store.mission(id: missionID), !current.tasks.isEmpty else {
                if Task.isCancelled, var stopped = self.store.mission(id: missionID) {
                    stopped.status = .cancelled
                    stopped.finishedAt = Date()
                    self.store.upsert(stopped)
                } else if self.store.mission(id: missionID)?.status == .planning {
                    self.store.appendEvent("plan_empty", title: "未生成任务图", detail: "请手动添加任务后运行", taskID: nil, to: missionID)
                }
                self.activeMissionID = nil
                return
            }
            // 模板任务、旧版本恢复任务同样遵守本次交付物勾选与强制证据链。
            let filtered = MissionGraphBuilder.ensuringEvidenceChain(
                MissionGraphBuilder.filtering(current.tasks, deliverables: current.deliverables)
            )
            if filtered != current.tasks {
                current.tasks = filtered
                self.store.upsert(current)
            }
            guard !current.tasks.isEmpty else {
                self.activeMissionID = nil
                return
            }
            self.execute(mission: current)
        }
    }

    /// 仅规划，不执行；用于新建 Mission 后先看图。
    func planOnly(missionID: UUID) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self, var mission = self.store.mission(id: missionID) else { return }
            await self.plan(&mission)
            // stop() may have written .cancelled while planning finished on a
            // stale local copy; never let the plan result resurrect the run.
            if Task.isCancelled, var stopped = self.store.mission(id: missionID) {
                stopped.status = .cancelled
                stopped.finishedAt = Date()
                self.store.upsert(stopped)
            }
            self.activeMissionID = nil
        }
    }

    /// Planning results must not overwrite a stop that landed while the model
    /// call was in flight (stop() writes .cancelled directly to the store).
    private func upsertPlanningResult(_ mission: inout ResearchMission) {
        if Task.isCancelled {
            mission.status = .cancelled
            mission.finishedAt = Date()
            mission.pauseReason = .userPaused
        }
        store.upsert(mission)
    }

    private func plan(_ mission: inout ResearchMission) async {
        isPlanning = true
        mission.status = .planning
        store.upsert(mission)
        defer { isPlanning = false }

        let router = ModelRouter(
            profiles: agentStore.snapshot.profiles,
            preferredProfileID: agentStore.snapshot.selectedProfileID,
            routingPolicy: workspace.settings.modelRoutingPolicy
        )
        let planningTask = MissionTask(title: "规划", kind: .plan, instruction: mission.question)
        do {
            let selected = try await router.client(for: planningTask)
            let context = AgentContext(projectID: mission.projectID, paperIDs: mission.paperIDs, datasetIDs: mission.datasetIDs)
            let packet = AgentContextBuilder.make(
                context: context, prompt: mission.question, store: workspace,
                conversationID: nil, runID: nil
            )
            let prompt = """
            \(MissionGraphBuilder.deliverablesPromptPrefix)
            已选交付物：\(mission.deliverables.items.map(\.title).sorted().joined(separator: "、"))
            研究问题：\(mission.question)
            可用项目资料：\(packet.userMessage.prefix(12_000))
            数据集：\(mission.datasetIDs.count) 个；论文：\(mission.paperIDs.count) 篇。
            如需要数据分析但没有真实数据，请安排“文献综合”而不是虚构数据。
            """
            let turn = try await selected.client.streamTurn(
                systemPrompt: MissionPlanParser.plannerPrompt,
                messages: [ModelWireMessage(role: "user", content: prompt)],
                tools: [], onText: { _ in }
            )
            guard let draft = MissionPlanParser.parse(turn.text) else {
                mission.status = .ready
                mission.pauseReason = .missingInput
                mission.pauseMessage = "规划结果无法解析。已保留问题，请手动添加任务或重新规划。"
                upsertPlanningResult(&mission)
                return
            }
            let filteredTasks = MissionGraphBuilder.filtering(draft.tasks, deliverables: mission.deliverables)
            let plannedTasks = MissionGraphBuilder.ensuringEvidenceChain(filteredTasks)
            mission.tasks = plannedTasks
            let issues = MissionGraphBuilder.validate(mission.tasks)
            guard issues.isEmpty else {
                mission.status = .ready
                mission.pauseReason = .missingInput
                mission.pauseMessage = issues.map(\.message).joined(separator: "；")
                upsertPlanningResult(&mission)
                return
            }
            mission.status = .ready
            mission.pauseReason = nil
            mission.pauseMessage = nil
            upsertPlanningResult(&mission)
            guard !Task.isCancelled else { return }
            store.appendEvent("plan_created", title: "已生成 \(plannedTasks.count) 个研究任务", detail: plannedTasks.map(\.title).joined(separator: " → "), taskID: nil, to: mission.id)
        } catch is CancellationError {
            mission.status = .cancelled
            mission.finishedAt = Date()
            mission.pauseReason = .userPaused
            mission.pauseMessage = "规划已停止；已保留问题和已有文件。"
            store.upsert(mission)
        } catch {
            if Task.isCancelled {
                mission.status = .cancelled
                mission.finishedAt = Date()
                store.upsert(mission)
                return
            }
            mission.status = .failed
            mission.pauseMessage = ModelErrorSanitizer.displayMessage(for: error)
            store.upsert(mission)
            lastError = mission.pauseMessage
        }
    }

    private func execute(mission: ResearchMission) {
        var workflow = MissionGraphBuilder.makeWorkflow(mission: mission, registry: registry)
        workflow = workflowStore.upsert(workflow)
        if var current = store.mission(id: mission.id) {
            current.workflowID = workflow.id
            store.upsert(current)
        }
        let execution = WorkflowExecutionViewModel(
            workflowStore: workflowStore,
            workspaceStore: workspace,
            agentStore: agentStore,
            registry: registry
        )
        self.execution = execution
        execution.missionDirectory = try? store.directory(for: mission)
        browserController.configureMission(id: mission.id, directory: execution.missionDirectory)
        execution.missionBrowserController = browserController
        execution.missionBrowserApproval = { [weak self] request in
            await self?.requestBrowserApproval(request) ?? nil
        }
        execution.missionNetworkForCode = mission.authorization.networkForCode
        execution.missionCodeExecutionAllowed = mission.authorization.executeCode
        execution.missionAuthorization = { kind in
            switch kind {
            case .literatureSearch, .webSearch: mission.authorization.literatureSearch
            case .note: mission.authorization.writeNotes
            case .datasetAnalysis, .chemistry: mission.authorization.existingDataAnalysis || mission.authorization.executeCode
            case .readFile: false
            case .fileWrite, .command: mission.authorization.executeCode
            }
        }
        execution.autoApproveMissionOperations = true
        execution.missionClientProvider = { [weak self] node in
            // 异步：云端模型需要在每次调用前读取/刷新账户会话令牌。
            guard let self else { throw WorkflowExecutionError.noModel }
            let kind = MissionTaskKind(alias: node.kind == "mission_code" ? "code" : (node.kind == "mission_evidence" ? "evidence_synthesis" : (["mission_export", "mission_manifest", "mission_archive"].contains(node.kind) ? "report" : "writing")))
            var task = MissionTask(title: node.title, kind: kind, instruction: "")
            task.forcedProfileID = UUID(uuidString: node.parameters["model_profile_id"]?.stringValue ?? "")
            let router = ModelRouter(
                profiles: self.agentStore.snapshot.profiles,
                preferredProfileID: self.agentStore.snapshot.selectedProfileID,
                routingPolicy: self.workspace.settings.modelRoutingPolicy
            )
            let selected = try await router.client(for: task)
            return BudgetGuardedClient(
                wrapping: selected.client,
                beforeCall: { [weak self] in
                    guard let self, var current = self.store.mission(id: mission.id) else { return }
                    do {
                        try ModelRouter(profiles: []).assertCanSpend(current.usage, budget: current.budget)
                    } catch {
                        current.status = .waiting
                        current.pauseReason = .budgetExceeded
                        current.pauseMessage = error.localizedDescription
                        self.store.upsert(current)
                        throw error
                    }
                },
                onTurn: { [weak self] input, output in
                    guard let self, var current = self.store.mission(id: mission.id) else { return }
                    current.usage.modelCalls += 1
                    current.usage.inputCharacters += input
                    current.usage.outputCharacters += output
                    let estimate = selected.profile.estimatedCost(inputCharacters: input, outputCharacters: output)
                    current.usage.estimatedCost += estimate.cost
                    if !estimate.known { current.usage.unknownCostCalls += 1 }
                    self.store.upsert(current)
                }
            )
        }

        store.appendEvent("dag_started", title: "开始执行任务图", detail: workflow.id.uuidString, taskID: nil, to: mission.id)
        execution.run(workflow: workflow, runtime: nil)
        observe(execution: execution, missionID: mission.id)
    }

    private func observe(execution: WorkflowExecutionViewModel, missionID: UUID) {
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard var mission = self.store.mission(id: missionID) else { return }
                if let run = execution.run {
                    sync(run: run, into: &mission)
                    if !execution.isRunning {
                        finalize(run: run, into: &mission)
                        self.activeMissionID = nil
                        return
                    }
                }
            }
        }
    }

    private func sync(run: WorkflowRun, into mission: inout ResearchMission) {
        let previous = mission
        let workflow = workflowStore.snapshot.workflows.first { $0.id == mission.workflowID }
        var skillCounts = Dictionary(uniqueKeysWithValues: mission.skillUsage.map { ($0.name, $0.count) })
        for state in run.nodeStates where countedSkillStatuses.contains(state.status) {
            guard let node = workflow?.node(state.nodeID) else { continue }
            let skill: String?
            switch node.kind {
            case "literature_search": skill = "文献检索"
            case "mission_evidence": skill = "证据核验"
            case "mission_code": skill = "代码执行"
            case "mission_export": skill = "报告导出"
            case "mission_archive": skill = "代码归档"
            case "mission_manifest": skill = "交付清单"
            case "agent_analysis": skill = "分析写作"
            default: skill = nil
            }
            let key = "\(run.id.uuidString)|\(state.nodeID.uuidString)"
            if let skill, !countedSkillNodeKeys.contains(key) {
                countedSkillNodeKeys.insert(key)
                skillCounts[skill, default: 0] += 1
            }
        }
        if skillCounts != Dictionary(uniqueKeysWithValues: mission.skillUsage.map { ($0.name, $0.count) }) {
            mission.skillUsage = skillCounts.map { MissionSkillUsage(name: $0.key, count: $0.value) }
                .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
        }
        let nodeStates = Dictionary(uniqueKeysWithValues: run.nodeStates.map { ($0.nodeID, $0) })
        for index in mission.tasks.indices {
            let taskID = mission.tasks[index].id
            let linkedNodeIDs = workflowNodeIDs(missionID: mission.id, taskID: taskID)
            let states = linkedNodeIDs.compactMap { nodeStates[$0] }
            guard !states.isEmpty else { continue }
            let state = aggregate(states: states, fallback: run.state(for: taskID))
            let oldStatus = mission.tasks[index].status
            let newStatus = MissionTaskStatus(from: state.status)
            if oldStatus != newStatus {
                mission.events.append(MissionEvent(
                    kind: "task_\(newStatus.rawValue)",
                    title: "\(mission.tasks[index].title)：\(newStatus.displayName)",
                    detail: AgentEventSanitizer.sanitize(state.error ?? state.detail, limit: 1_600).text,
                    taskID: mission.tasks[index].id
                ))
            }
            mission.tasks[index].status = newStatus
            mission.tasks[index].startedAt = state.startedAt
            mission.tasks[index].finishedAt = state.finishedAt
            mission.tasks[index].errorSummary = state.error
            mission.tasks[index].outputSummary = state.detail
            let outputs = state.outputs
            var files: [WorkflowFileRef]?
            if case .fileRefs(let refs)? = outputs["file"]?.payload { files = refs }
            else if case .fileRefs(let refs)? = outputs["files"]?.payload { files = refs }
            if let files {
                mission.tasks[index].outputFiles = files.map(\.relativePath)
                register(files: files, taskID: mission.tasks[index].id, into: &mission)
            }
        }
        // 独立的报告/网站/幻灯片导出节点与清单节点不归属某个阶段，
        // 它们的文件也要进入 Mission 产物列表（taskID=nil）。
        if let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == mission.workflowID }) {
            for state in run.nodeStates {
                guard workflow.node(state.nodeID)?.missionTaskID == nil else { continue }
                let outputs = state.outputs
                var files: [WorkflowFileRef]?
                if case .fileRefs(let refs)? = outputs["file"]?.payload { files = refs }
                else if case .fileRefs(let refs)? = outputs["files"]?.payload { files = refs }
                if let files { register(files: files, taskID: nil, into: &mission) }
            }
        }
        if mission.events.count > 2_000 { mission.events.removeFirst(mission.events.count - 2_000) }
        mission.status = .running
        // 轮询每 400ms 触发一次；状态没有变化时不重写 missions.json / timeline，
        // 避免任务越多越卡，也避免画布观察到无意义的全局刷新。
        guard mission != previous else { return }
        store.upsert(mission)
        store.saveTimeline(for: mission)
        if let directory = try? store.directory(for: mission) {
            MissionMemory.update(mission: mission, directory: directory, workflow: workflowStore.snapshot.workflows.first { $0.id == mission.workflowID })
        }
    }

    private func workflowNodeIDs(missionID: UUID, taskID: UUID) -> [UUID] {
        guard let workflowID = store.mission(id: missionID)?.workflowID,
              let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == workflowID }) else {
            return [taskID]
        }
        let ids = workflow.nodes.filter { $0.missionTaskID == taskID }.map(\.id)
        return ids.isEmpty ? [taskID] : ids
    }

    private func aggregate(states: [WorkflowNodeRunState], fallback: WorkflowNodeRunState?) -> WorkflowNodeRunState {
        if states.count == 1, let only = states.first { return only }
        var result = fallback ?? WorkflowNodeRunState(nodeID: states.first?.nodeID ?? UUID())
        if states.contains(where: { $0.status == .running }) {
            result.status = .running
        } else if states.contains(where: { $0.status == .awaitingApproval || $0.status == .awaitingCheckpoint }) {
            result.status = .awaitingApproval
        } else if states.contains(where: { $0.status == .failed }) {
            result.status = .failed
            result.error = states.first(where: { $0.status == .failed })?.error
        } else if states.contains(where: { $0.status == .cancelled }) {
            result.status = .cancelled
        } else if states.allSatisfy({ $0.status == .succeeded || $0.status == .skipped }) {
            result.status = .succeeded
        } else {
            result.status = states.first?.status ?? .queued
        }
        result.startedAt = states.compactMap(\.startedAt).min()
        result.finishedAt = states.compactMap(\.finishedAt).max()
        result.detail = states.compactMap { $0.detail }.filter { !$0.isEmpty }.joined(separator: "；")
        result.outputs = states.reduce(into: [:]) { partial, state in
            for (key, value) in state.outputs { partial["\(state.nodeID.uuidString.prefix(8))_\(key)"] = value }
        }
        return result
    }

    private func register(files: [WorkflowFileRef], taskID: UUID?, into mission: inout ResearchMission) {
        // 同一 run 内同一路径只登记一次；新 run 可产生同一文件的新归属，
        // 历史产物继续保留给旧回执。
        let runID = activeRunIDs[mission.id]
        var registered = Set(mission.artifacts.filter { $0.missionRunID == runID }.map(\.relativePath))
        let directory = try? store.directory(for: mission)
        for file in files where !file.relativePath.isEmpty {
            let key = file.relativePath
            guard !registered.contains(key) else { continue }
            var sha: String?
            var size = file.byteCount
            if let directory,
               let url = secureFileURL(relativePath: file.relativePath, directory: directory),
               let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               values.fileSize ?? 0 <= 20_000_000,
               let data = try? Data(contentsOf: url) {
                sha = SHA256Hex.hash(data)
                size = values.fileSize ?? data.count
            }
            let category = MissionArtifactLibrary.category(relativePath: file.relativePath)
            mission.artifacts.append(MissionArtifact(
                name: MissionArtifactLibrary.displayName(for: file.relativePath),
                relativePath: file.relativePath,
                kind: URL(fileURLWithPath: file.fileName).pathExtension.lowercased(),
                taskID: taskID,
                missionRunID: runID,
                size: size,
                sha256: sha,
                conversationID: mission.conversationID,
                sourceTurnID: activeTurnIDs[mission.id] ?? nil,
                isPrimary: MissionArtifactLibrary.isPrimary(relativePath: file.relativePath, category: category),
                category: category,
                logicalPath: file.relativePath
            ))
            registered.insert(key)
        }
    }

    private func secureFileURL(relativePath: String, directory: URL) -> URL? {
        let root = directory.standardizedFileURL
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { return nil }
        return url
    }

    private func finalize(run: WorkflowRun, into mission: inout ResearchMission) {
        switch run.status {
        case .succeeded:
            mission.status = .succeeded
            mission.finishedAt = Date()
            mission.events.append(MissionEvent(
                kind: "mission_completed", title: "任务完成",
                detail: "已生成 \(mission.artifacts.count) 个登记产物", taskID: nil
            ))
        case .cancelled:
            mission.status = .cancelled
            mission.finishedAt = Date()
        case .interrupted:
            mission.status = .waiting
            mission.pauseReason = .userPaused
            mission.pauseMessage = run.error ?? "运行中断"
        default:
            let failed = mission.tasks.first(where: { $0.status == .failed })
            mission.status = .failed
            mission.pauseReason = .repeatedFailure
            mission.pauseMessage = failed?.errorSummary ?? run.error ?? "任务失败"
        }
        reconcileUnregisteredFiles(into: &mission)
        if let directory = try? store.directory(for: mission),
           let snapshots = runArtifactSnapshots[mission.id] {
            MissionArtifactVersioning.finishRunSnapshots(
                mission: &mission,
                directory: directory,
                snapshots: snapshots
            )
            runArtifactSnapshots[mission.id] = nil
        }
        if mission.events.count > 2_000 { mission.events.removeFirst(mission.events.count - 2_000) }
        // sync 在状态无变化时会提前返回；终态必须强制保存一次，避免 completed 事件丢失。
        store.upsert(mission)
        store.saveTimeline(for: mission)
        if let directory = try? store.directory(for: mission) {
            MissionMemory.update(mission: mission, directory: directory, workflow: workflowStore.snapshot.workflows.first { $0.id == mission.workflowID })
        }
        postMissionResultToConversation(mission)
    }

    private func reconcileUnregisteredFiles(into mission: inout ResearchMission) {
        guard let directory = try? store.directory(for: mission),
              let baseline = directoryBaselines[mission.id] else { return }
        let added = MissionArtifactLibrary.reconcile(
            directory: directory,
            baseline: baseline,
            existing: mission.artifacts,
            conversationID: mission.conversationID,
            sourceTurnID: activeTurnIDs[mission.id] ?? nil,
            missionRunID: activeRunIDs[mission.id]
        )
        guard !added.isEmpty else { return }
        mission.artifacts.append(contentsOf: added)
        mission.events.append(MissionEvent(
            kind: "artifacts_reconciled",
            title: "补充登记 \(added.count) 个文件",
            detail: added.map(\.relativePath).joined(separator: "\n"),
            taskID: nil
        ))
        directoryBaselines[mission.id] = MissionArtifactLibrary.snapshot(directory: directory)
    }

    private func postMissionResultToConversation(_ mission: ResearchMission) {
        guard let conversationID = mission.conversationID,
              var conversation = agentStore.snapshot.conversations.first(where: { $0.id == conversationID }) else { return }
        if let resultID = mission.lastResultMessageID,
           conversation.messages.contains(where: { $0.id == resultID }) { return }
        let text: String
        switch mission.status {
        case .succeeded:
            text = "任务已完成。\n\n证据链与交付文件已保存；本轮产物已列在下方，也可在右侧“文件 → 产物”中查看全部文件。"
        case .failed:
            text = "任务暂停/失败：\(mission.pauseMessage ?? "请在右侧执行动态中查看原因")。\n\n已生成的文件和证据仍保留；可在右侧查看日志与可用的重试操作。"
        case .cancelled:
            text = "任务已停止。已生成的文件与证据仍保留在任务目录。"
        default:
            return
        }
        let result = AgentMessage(role: .assistant, content: text)
        conversation.messages.append(result)
        conversation.updatedAt = Date()
        agentStore.update(conversation)
        if var stored = store.mission(id: mission.id) {
            stored.lastResultMessageID = result.id
            let runArtifacts = stored.artifacts.filter { $0.missionRunID == stored.lastRunID }
            for index in stored.artifacts.indices where runArtifacts.contains(where: { $0.id == stored.artifacts[index].id }) {
                stored.artifacts[index].sourceMessageID = result.id
            }
            store.upsert(stored)
        }
    }

    private func requestBrowserApproval(_ request: BrowserApprovalRequest) async -> Bool? {
        if approvalMode != "manual" { return true }
        browserController.presentApproval(request)
        guard let missionID = activeMissionID else {
            browserController.dismissApproval(toolCallID: request.toolCallID)
            return nil
        }
        store.appendEvent(
            "browser_approval_required",
            title: "等待浏览器操作批准",
            detail: request.summary,
            taskID: nil,
            to: missionID
        )
        browserApprovalDecisions[request.id] = nil
        while !Task.isCancelled {
            if let decision = browserApprovalDecisions.removeValue(forKey: request.id) {
                browserController.beginResolving(request)
                browserController.dismissApproval(toolCallID: request.toolCallID)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    self?.browserController.endResolving(request)
                }
                return decision
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        browserApprovalDecisions.removeValue(forKey: request.id)
        browserController.dismissApproval(toolCallID: request.toolCallID)
        browserController.endResolving(request)
        return nil
    }

    func resolveBrowserApproval(id: UUID, approved: Bool) {
        guard browserController.pendingApprovals.contains(where: { $0.id == id }) else { return }
        browserApprovalDecisions[id] = approved
    }

    func stop() {
        for request in browserController.pendingApprovals {
            browserApprovalDecisions[request.id] = false
        }
        execution?.cancel()
        task?.cancel()
        if let id = activeMissionID, var mission = store.mission(id: id) {
            mission.status = .cancelled
            mission.finishedAt = Date()
            store.upsert(mission)
        }
        activeMissionID = nil
    }

    func retryFailed(missionID: UUID) {
        guard let mission = store.mission(id: missionID) else { return }
        run(missionID: missionID)
    }
}

private extension MissionTaskStatus {
    init(from workflow: WorkflowNodeStatus) {
        switch workflow {
        case .idle, .queued: self = .pending
        case .running: self = .running
        case .awaitingApproval, .awaitingCheckpoint: self = .waiting
        case .succeeded: self = .succeeded
        case .failed: self = .failed
        case .skipped: self = .skipped
        case .cancelled, .interrupted: self = .cancelled
        }
    }
}

/// 在不修改 ModelClient 协议的前提下采集调用次数与字符量。
private struct BudgetGuardedClient: AgentModelClient {
    let wrapping: any AgentModelClient
    let beforeCall: @MainActor () throws -> Void
    let onTurn: @MainActor (Int, Int) -> Void

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        try await MainActor.run(body: beforeCall)
        let input = systemPrompt.count + messages.reduce(0) { $0 + ($1.content?.count ?? 0) }
        let turn = try await wrapping.streamTurn(systemPrompt: systemPrompt, messages: messages, tools: tools, onText: onText)
        let output = turn.text.count + turn.toolCalls.reduce(0) { $0 + $1.argumentsJSON.count }
        await MainActor.run { onTurn(input, output) }
        return turn
    }
}
