import Foundation
import Observation
import Darwin

@MainActor
@Observable
final class WorkflowStore {
    private(set) var snapshot = WorkflowStateSnapshot()
    private(set) var isLoading = false
    var lastError: String?

    let supportDirectory: URL
    var writeGate: WorkspaceWriteGate?
    var saveFailure: Error?
    private let workflowsURL: URL
    private let paths: WorkspacePaths?
    private let runsDirectory: URL
    private let artifactsDirectory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Process-local mutual exclusion across multiple executor instances.
    /// Claims are intentionally not persisted; launch recovery marks orphaned
    /// running records interrupted before any continuation is offered.
    private var activeWorkflowRuns: [UUID: UUID] = [:]

    init(storageDirectory: URL? = nil) {
        let base = storageDirectory ?? fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("ResearchOS", isDirectory: true)
        supportDirectory = base
        workflowsURL = base.appendingPathComponent("workflows.json")
        let workspacePaths = try? WorkspacePaths(root: base)
        paths = workspacePaths
        runsDirectory = workspacePaths?.runs ?? base.appendingPathComponent("Runs", isDirectory: true)
        artifactsDirectory = workspacePaths?.artifacts ?? base.appendingPathComponent("Artifacts", isDirectory: true)

        encoder = WorkflowJSON.makeEncoder()
        decoder = WorkflowJSON.makeDecoder()

        if paths != nil {
            try? fileManager.createDirectory(at: runsDirectory, withIntermediateDirectories: true)
            try? fileManager.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)
        }
        load()
    }

    var selectedWorkflow: ResearchWorkflow? {
        get {
            guard let id = snapshot.selectedWorkflowID else { return nil }
            return snapshot.workflows.first { $0.id == id }
        }
        set {
            guard let newValue else { return }
            upsert(newValue)
        }
    }

    func load() {
        guard let paths, (try? paths.validateRootIdentity()) != nil else {
            lastError = "无法确认工作区根目录身份，工作流未加载"
            return
        }
        guard fileManager.fileExists(atPath: workflowsURL.path) else { return }
        do {
            let data = try Data(contentsOf: workflowsURL)
            snapshot = try decoder.decode(WorkflowStateSnapshot.self, from: data)
            let migrated = snapshot.workflows.map { normalizeSchema($0) }
            if migrated != snapshot.workflows {
                snapshot.workflows = migrated
                save()
            }
        } catch {
            lastError = "无法读取工作流：\(error.localizedDescription)"
            quarantineCorruptWorkflowFile()
        }
    }

    func save() {
        do {
            try saveOrThrow()
        } catch {
            lastError = "无法保存工作流：\(error.localizedDescription)"
        }
    }

    func saveOrThrow() throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        guard let paths else { throw WorkspaceStoreError.inactive }
        try paths.validateRootIdentity()
        if let saveFailure { throw saveFailure }
        let data = try encoder.encode(snapshot)
        try data.write(to: workflowsURL, options: .atomic)
        lastError = nil
    }

    /// Agent 画布提案的原子提交：先替换内存候选，再持久化；保存失败时
    /// 恢复旧快照并尝试把旧快照写回，避免内存与磁盘出现两个版本。
    func commitAgentCanvasWorkflow(_ workflow: ResearchWorkflow, expectedBase: ResearchWorkflow? = nil) throws {
        guard let index = snapshot.workflows.firstIndex(where: { $0.id == workflow.id }) else {
            throw WorkspaceStoreError.persistence("要提交的画布不存在")
        }
        let previous = snapshot.workflows[index]
        if let expectedBase, expectedBase != previous {
            throw WorkspaceStoreError.persistence("画布在审批后已被修改，请重新生成提案")
        }
        snapshot.workflows[index] = workflow
        do {
            try saveOrThrow()
        } catch {
            snapshot.workflows[index] = previous
            try? saveOrThrow()
            throw error
        }
    }

    @discardableResult
    func createWorkflow(name: String = "未命名工作流", projectID: UUID?) -> ResearchWorkflow? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let workflow = ResearchWorkflow(name: trimmed, projectID: projectID)
        snapshot.workflows.insert(workflow, at: 0)
        snapshot.selectedWorkflowID = workflow.id
        save()
        return workflow
    }

    @discardableResult
    func upsert(_ workflow: ResearchWorkflow) -> ResearchWorkflow {
        var updated = normalizeSchema(workflow)
        updated.updatedAt = Date()
        if let index = snapshot.workflows.firstIndex(where: { $0.id == workflow.id }) {
            snapshot.workflows[index] = updated
        } else {
            snapshot.workflows.insert(updated, at: 0)
        }
        if snapshot.selectedWorkflowID == nil {
            snapshot.selectedWorkflowID = updated.id
        }
        save()
        return updated
    }

    func select(id: UUID) {
        guard snapshot.workflows.contains(where: { $0.id == id }) else { return }
        snapshot.selectedWorkflowID = id
        save()
    }

    func renameWorkflow(id: UUID, name: String) {
        guard let index = snapshot.workflows.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        snapshot.workflows[index].name = trimmed
        snapshot.workflows[index].updatedAt = Date()
        save()
    }

    func moveWorkflow(id: UUID, projectID: UUID?) {
        guard let index = snapshot.workflows.firstIndex(where: { $0.id == id }) else { return }
        snapshot.workflows[index].projectID = projectID
        snapshot.workflows[index].updatedAt = Date()
        save()
    }

    func delete(id: UUID) {
        snapshot.workflows.removeAll { $0.id == id }
        snapshot.runSummaries.removeAll { $0.workflowID == id }
        if snapshot.selectedWorkflowID == id {
            snapshot.selectedWorkflowID = snapshot.workflows.first?.id
        }
        save()
    }

    @discardableResult
    func detachWorkflows(from projectID: UUID) throws -> [UUID: UUID?] {
        let previous = snapshot.workflows
        for index in snapshot.workflows.indices where snapshot.workflows[index].projectID == projectID {
            snapshot.workflows[index].projectID = nil
            snapshot.workflows[index].updatedAt = Date()
        }
        guard previous.contains(where: { $0.projectID == projectID }) else { return [:] }
        do {
            try saveOrThrow()
            return Dictionary(uniqueKeysWithValues: previous.filter { $0.projectID == projectID }.map { ($0.id, $0.projectID) })
        } catch {
            snapshot.workflows = previous
            throw error
        }
    }

    func restoreWorkflowProjectIDs(_ values: [UUID: UUID?]) throws {
        guard !values.isEmpty else { return }
        for index in snapshot.workflows.indices {
            if let value = values[snapshot.workflows[index].id] {
                snapshot.workflows[index].projectID = value
            }
        }
        try saveOrThrow()
    }

    @discardableResult
    func duplicate(_ workflow: ResearchWorkflow) -> ResearchWorkflow {
        var copy = workflow
        copy.id = UUID()
        copy.name = "\(workflow.name) 副本"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.nodes = workflow.nodes.map { node in
            var node = node
            node.id = UUID()
            node.x += 32
            node.y += 32
            return node
        }
        let nodeIDMap = Dictionary(uniqueKeysWithValues: zip(workflow.nodes.map(\.id), copy.nodes.map(\.id)))
        copy.edges = workflow.edges.compactMap { edge in
            guard let oldIndex = workflow.nodes.firstIndex(where: { $0.id == edge.sourceNodeID }),
                  let targetIndex = workflow.nodes.firstIndex(where: { $0.id == edge.targetNodeID }) else { return nil }
            var edge = edge
            edge.id = UUID()
            edge.sourceNodeID = copy.nodes[oldIndex].id
            edge.targetNodeID = copy.nodes[targetIndex].id
            return edge
        }
        var groupIDMap: [UUID: UUID] = [:]
        copy.groups = workflow.groups.map { group in
            var group = group
            let newGroupID = UUID()
            groupIDMap[group.id] = newGroupID
            group.id = newGroupID
            group.nodeIDs = group.nodeIDs.compactMap { nodeIDMap[$0] }
            return group
        }
        copy.annotations = workflow.annotations.map { annotation in
            var annotation = annotation
            annotation.id = UUID()
            annotation.targetNodeIDs = annotation.targetNodeIDs.compactMap { nodeIDMap[$0] }
            annotation.targetGroupIDs = annotation.targetGroupIDs.compactMap { groupIDMap[$0] }
            annotation.x += 32
            annotation.y += 32
            return annotation
        }
        snapshot.workflows.insert(copy, at: 0)
        snapshot.selectedWorkflowID = copy.id
        save()
        return copy
    }

    func claimWorkflow(_ workflowID: UUID, runID: UUID) -> Bool {
        if let existing = activeWorkflowRuns[workflowID], existing != runID { return false }
        activeWorkflowRuns[workflowID] = runID
        return true
    }

    func releaseWorkflow(_ workflowID: UUID, runID: UUID) {
        guard activeWorkflowRuns[workflowID] == runID else { return }
        activeWorkflowRuns.removeValue(forKey: workflowID)
    }

    func activeRunID(for workflowID: UUID) -> UUID? {
        activeWorkflowRuns[workflowID]
    }

    func recordRun(_ run: WorkflowRun) {
        guard writeGate?.isActive != false,
              let paths,
              (try? paths.validateRootIdentity()) != nil else { return }
        let summary = WorkflowRunSummary(
            id: run.id,
            workflowID: run.workflowID,
            workflowName: run.workflowName,
            status: run.status,
            startedAt: run.startedAt,
            finishedAt: run.finishedAt,
            parentRunID: run.parentRunID,
            rootRunID: run.rootRunID,
            reason: run.reason,
            completedNodeCount: run.nodeStates.filter { $0.status == .succeeded }.count,
            totalNodeCount: run.workflowSnapshot.nodes.count
        )
        if let index = snapshot.runSummaries.firstIndex(where: { $0.id == run.id }) {
            snapshot.runSummaries[index] = summary
        } else {
            snapshot.runSummaries.insert(summary, at: 0)
        }
        if snapshot.runSummaries.count > 100 {
            snapshot.runSummaries = Array(snapshot.runSummaries.prefix(100))
        }
        save()

        do {
            try paths.validateRootIdentity()
            try verifyOrdinaryDirectory(runsDirectory)
            let data = try encoder.encode(run)
            let url = runsDirectory.appendingPathComponent("\(run.id.uuidString).json")
            try data.write(to: url, options: .atomic)
        } catch {
            lastError = "无法保存运行记录：\(error.localizedDescription)"
        }
    }

    func loadRun(id: UUID) throws -> WorkflowRun {
        let url = runsDirectory.appendingPathComponent("\(id.uuidString).json")
        let data = try Data(contentsOf: url)
        return try decoder.decode(WorkflowRun.self, from: data)
    }

    /// Marks process-orphaned runs once when a workspace session opens. The
    /// in-memory executor has no continuation after launch, so leaving an
    /// old checkpoint card actionable would be dishonest.
    @discardableResult
    func markInterruptedRuns(except activeRunID: UUID? = nil) -> [UUID] {
        guard writeGate?.isActive != false else { return [] }
        var interrupted: [UUID] = []
        let candidates = snapshot.runSummaries.filter { summary in
            guard summary.id != activeRunID else { return false }
            switch summary.status {
            case .queued, .running: return true
            default: return false
            }
        }
        for summary in candidates {
            guard var run = try? loadRun(id: summary.id) else { continue }
            guard run.id != activeRunID, run.finishedAt == nil || run.status == .running || run.status == .queued else { continue }
            run.status = .interrupted
            run.error = "应用退出或工作区切换中断了本次执行；已完成节点的输出仍可查看，不能恢复原等待中的进程。"
            run.finishedAt = run.finishedAt ?? Date()
            for index in run.nodeStates.indices {
                switch run.nodeStates[index].status {
                case .queued, .running, .awaitingApproval, .awaitingCheckpoint:
                    run.nodeStates[index].status = .interrupted
                    run.nodeStates[index].detail = "运行已中断；可从已完成节点创建新的重放尝试"
                    run.nodeStates[index].finishedAt = run.nodeStates[index].finishedAt ?? Date()
                    if run.nodeStates[index].checkpoint?.decision == nil {
                        run.nodeStates[index].checkpoint?.updatedAt = Date()
                    }
                default:
                    break
                }
            }
            recordRun(run)
            interrupted.append(run.id)
        }
        return interrupted
    }

    func runDirectory(for runID: UUID) throws -> URL {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        guard let paths else { throw WorkspaceStoreError.inactive }
        try paths.validateRootIdentity()
        try verifyOrdinaryDirectory(artifactsDirectory)
        let url = artifactsDirectory.appendingPathComponent(runID.uuidString, isDirectory: true)
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        }
        try paths.validateRootIdentity()
        try verifyOrdinaryDirectory(artifactsDirectory)
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkspaceStoreError.persistence("运行产物目录不是普通文件夹")
        }
        return url
    }

    private func verifyOrdinaryDirectory(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkspaceStoreError.persistence("\(url.lastPathComponent) 是链接或不可用，已停止写入")
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolved == url.standardizedFileURL.path else {
            throw WorkspaceStoreError.persistence("\(url.lastPathComponent) 的真实路径发生变化")
        }
    }

    func exportWorkflow(_ workflow: ResearchWorkflow, to destination: URL) throws {
        let data = try encoder.encode(workflow)
        try data.write(to: destination, options: .atomic)
    }

    private func normalizeSchema(_ workflow: ResearchWorkflow) -> ResearchWorkflow {
        var workflow = workflow
        for index in workflow.nodes.indices {
            let kind = workflow.nodes[index].kind
            guard let definition = WorkflowNodeRegistry.shared.definition(for: kind) else { continue }
            if kind == "agent_analysis",
               workflow.nodes[index].inputs.contains(where: { $0.id == "sources" }) {
                workflow.nodes[index].inputs = definition.inputs
            }
            if kind == "condition" {
                workflow.nodes[index].inputs = definition.inputs
                workflow.nodes[index].outputs = definition.outputs
            }
            if ["report_output", "note_approval"].contains(kind),
               !workflow.nodes[index].inputs.contains(where: { $0.id == "when" }) {
                workflow.nodes[index].inputs = definition.inputs
            }
            if kind == "report_output" {
                // R2 expands the legacy two-port node. Existing parameters
                // retain their values; missing delivery fields use defaults.
                workflow.nodes[index].inputs = definition.inputs
                workflow.nodes[index].outputs = definition.outputs
                if workflow.nodes[index].parameters["delivery_type"] == nil {
                    workflow.nodes[index].parameters["delivery_type"] = .string(WorkflowDeliveryType.researchReport.rawValue)
                }
                if workflow.nodes[index].parameters["requirements"] == nil {
                    workflow.nodes[index].parameters["requirements"] = .string("")
                }
            }
        }
        for index in workflow.edges.indices {
            let edge = workflow.edges[index]
            guard let source = workflow.node(edge.sourceNodeID),
                  let target = workflow.node(edge.targetNodeID) else { continue }
            if target.kind == "agent_analysis" && edge.targetPortID == "sources" {
                switch edge.sourcePortID {
                case "citations": workflow.edges[index].targetPortID = "citations"
                case "datasets": workflow.edges[index].targetPortID = "dataset_refs"
                case "table", "quality": workflow.edges[index].targetPortID = edge.sourcePortID == "table" ? "tables" : "documents"
                case "papers": workflow.edges[index].targetPortID = "paper_refs"
                default: workflow.edges[index].targetPortID = "documents"
                }
            }
            if source.kind == "condition", ["true", "false"].contains(edge.sourcePortID),
               target.inputs.contains(where: { $0.id == "when" }) {
                workflow.edges[index].targetPortID = "when"
            }
        }
        return workflow
    }

    private func quarantineCorruptWorkflowFile() {
        let formatter = ISO8601DateFormatter()
        let destination = workflowsURL.deletingLastPathComponent()
            .appendingPathComponent("workflows-corrupt-\(formatter.string(from: Date())).json")
        try? fileManager.moveItem(at: workflowsURL, to: destination)
    }
}
