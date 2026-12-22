import SwiftUI

struct CodexSplitWorkflowView: View {
    let conversation: AgentConversation?
    let runtime: AgentRuntime?
    let execution: WorkflowExecutionViewModel?
    let workflow: ResearchWorkflow?
    @Binding var prompt: String
    let onSend: () -> Void
    let onBackToChat: () -> Void
    @State private var presentedCheckpoint: WorkflowCheckpointRequest?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Text(conversation?.title ?? "新对话")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    if execution?.isRunning == true {
                        Text("工作流运行中")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.green)
                        Button("全部停止") { execution?.cancel() }
                            .buttonStyle(.plain)
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.tertiary)
                            .padding(.leading, 8)
                    }
                }
                .padding(.horizontal, 15)
                .frame(height: 45)
                Divider().overlay(CodexTheme.border)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(conversation?.messages.suffix(8) ?? []) { message in
                            CodexMessageRow(message: message, papers: [])
                        }
                        if let approval = runtime?.state(for: conversation?.id)?.pendingApproval {
                            Text("等待批准：\(approval.displayTitle)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(CodexTheme.orange)
                            HStack {
                                Spacer()
                                CodexButton(title: "拒绝", compact: true) {
                                    runtime?.resolveApproval(conversationID: conversation?.id, approved: false)
                                }
                                CodexButton(title: "批准", style: .primary, compact: true) {
                                    runtime?.resolveApproval(conversationID: conversation?.id, approved: true)
                                }
                            }
                        }
                    }
                    .padding(16)
                }

                HStack(spacing: 8) {
                    TextField("继续追问…", text: $prompt, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .lineLimit(1...4)
                        .onSubmit(onSend)
                    Button(action: onSend) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(CodexTheme.text)
                    }
                    .buttonStyle(.plain)
                }
                .padding(11)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).stroke(CodexTheme.border) }
                .padding(12)
            }
            .frame(minWidth: 330, idealWidth: 390)
            .background(CodexTheme.background)

            Divider().overlay(CodexTheme.border)

            VStack(spacing: 0) {
                HStack {
                    Text(workflow?.name ?? "工作流")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button("返回画布") { onBackToChat() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .padding(.horizontal, 14)
                .frame(height: 45)
                Divider().overlay(CodexTheme.border)

                if let execution, let checkpoint = execution.pendingCheckpoint {
                    Button {
                        presentedCheckpoint = checkpoint
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "hand.raised.fill")
                                .foregroundStyle(CodexTheme.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("检查点等待补充：\(checkpoint.title)")
                                    .font(.system(size: 10, weight: .medium))
                                Text("提交指导与资料后才会继续下游；可稍后处理或停止此分支。")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(CodexTheme.tertiary)
                            }
                            Spacer()
                            Text("处理").font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(CodexTheme.secondary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(CodexTheme.orange.opacity(0.08))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(CodexTheme.border)
                }

                if let execution, !execution.pendingApprovals.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(execution.pendingApprovals, id: \.toolCallID) { approval in
                            HStack(spacing: 9) {
                                Image(systemName: "checkmark.shield.fill").foregroundStyle(CodexTheme.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("等待批准：\(approval.displayTitle)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(CodexTheme.secondary)
                                    if let nodeID = UUID(uuidString: approval.toolCallID) {
                                        Text(workflow?.node(nodeID)?.title ?? "笔记节点")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(CodexTheme.tertiary)
                                    }
                                }
                                Spacer()
                                CodexButton(title: "拒绝", compact: true) {
                                    resolve(approval, approved: false, in: execution)
                                }
                                CodexButton(title: "批准", style: .primary, compact: true) {
                                    resolve(approval, approved: true, in: execution)
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(CodexTheme.orange.opacity(0.08))
                            if approval.toolCallID != execution.pendingApprovals.last?.toolCallID {
                                Divider().overlay(CodexTheme.border)
                            }
                        }
                        Divider().overlay(CodexTheme.border)
                    }
                }

                if let run = execution?.run, let workflow {
                    let branches = WorkflowBranchAnalyzer.branches(in: workflow)
                    HStack(spacing: 1) {
                        ForEach(Array(branches.prefix(2).enumerated()), id: \.offset) { index, branch in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack {
                                    Circle().fill(CodexTheme.green).frame(width: 6, height: 6)
                                    Text("\(index == 0 ? "A" : "B") · \(branchTitle(branch))")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Spacer()
                                    if let running = branch.first(where: { run.state(for: $0)?.status == .running }) {
                                        Button("停止") { execution?.cancelNode(running) }
                                            .buttonStyle(.plain)
                                            .font(.system(size: 9))
                                            .foregroundStyle(CodexTheme.tertiary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                Divider().overlay(CodexTheme.border)
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 12) {
                                        ForEach(branch, id: \.self) { nodeID in
                                            if let state = run.state(for: nodeID) {
                                                VStack(alignment: .leading, spacing: 5) {
                                                    HStack {
                                                        Text(nodeTitle(nodeID))
                                                            .font(.system(size: 10, weight: .medium))
                                                        Spacer()
                                                        Text(statusText(state.status))
                                                            .font(.system(size: 8.5))
                                                            .foregroundStyle(statusColor(state.status))
                                                    }
                                                    Text(state.detail)
                                                        .font(.system(size: 9))
                                                        .foregroundStyle(CodexTheme.tertiary)
                                                        .lineLimit(3)
                                                    if let output = state.outputs.values.first {
                                                        Text(output.summary)
                                                            .font(.system(size: 8.5))
                                                            .foregroundStyle(CodexTheme.secondary)
                                                            .lineLimit(2)
                                                    }
                                                }
                                                .padding(9)
                                                .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                                                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
                                            }
                                        }
                                    }
                                    .padding(12)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(CodexTheme.background.opacity(0.5))
                        }
                    }
                } else {
                    CodexEmptyPanel(symbol: "point.3.connected.trianglepath.dotted", title: "尚未运行", message: "在画布中点击运行后，各分支的状态和输出会显示在这里。")
                }
            }
            .frame(minWidth: 380)
            .background(WorkflowCanvasColors.background)
        }
        .sheet(item: $presentedCheckpoint) { request in
            WorkflowCheckpointPanel(
                request: request,
                onResolve: { decision in
                    execution?.resolveCheckpoint(nodeID: request.nodeID, decision: decision)
                    presentedCheckpoint = nil
                },
                onDefer: { presentedCheckpoint = nil }
            )
        }
        .onChange(of: execution?.pendingCheckpoint?.id) { _, _ in
            guard presentedCheckpoint == nil else { return }
            presentedCheckpoint = execution?.pendingCheckpoint
        }
    }

    private func resolve(_ approval: PendingApproval, approved: Bool, in execution: WorkflowExecutionViewModel) {
        let nodeID = UUID(uuidString: approval.toolCallID)
        execution.resolveApproval(
            nodeID: nodeID,
            approvalID: approval.id,
            executionID: approval.action?.executionID,
            approved: approved
        )
    }

    private func nodeTitle(_ id: UUID) -> String {
        workflow?.node(id)?.title ?? "节点"
    }

    private func branchTitle(_ branch: [UUID]) -> String {
        branch.first.flatMap { workflow?.node($0)?.title } ?? "执行分支"
    }

    private func statusText(_ status: WorkflowNodeStatus) -> String {
        switch status {
        case .idle: "待配置"
        case .queued: "等待"
        case .running: "运行中"
        case .succeeded: "完成"
        case .failed: "失败"
        case .skipped: "跳过"
        case .awaitingApproval: "待批准"
        case .awaitingCheckpoint: "待补充"
        case .cancelled: "取消"
        case .interrupted: "已中断"
        }
    }

    private func statusColor(_ status: WorkflowNodeStatus) -> Color {
        switch status {
        case .succeeded: CodexTheme.green
        case .running: CodexTheme.blue
        case .failed: Color.red
        case .awaitingApproval, .awaitingCheckpoint: CodexTheme.orange
        case .skipped, .cancelled, .interrupted, .idle, .queued: CodexTheme.tertiary
        }
    }
}

enum WorkflowTemplateKind: String, CaseIterable, Identifiable {
    case literature
    case data
    var id: String { rawValue }

    var title: String {
        switch self {
        case .literature: "文献证据综述"
        case .data: "实验数据质量检查"
        }
    }

    var subtitle: String {
        switch self {
        case .literature: "项目输入 → PDF 读取 → Agent 综合 → Markdown 报告"
        case .data: "项目输入 → CSV 结构与质量检查 → 报告"
        }
    }

    var symbol: String {
        switch self {
        case .literature: "doc.richtext"
        case .data: "tablecells"
        }
    }
}

struct WorkflowTemplatePicker: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (WorkflowTemplateKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("从研究模板开始").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.plain).foregroundStyle(CodexTheme.secondary)
            }
            ForEach(WorkflowTemplateKind.allCases) { template in
                Button { onSelect(template) } label: {
                    HStack(spacing: 13) {
                        Image(systemName: template.symbol)
                            .font(.system(size: 18, weight: .light))
                            .frame(width: 34, height: 34)
                            .background(CodexTheme.hover, in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(template.title).font(.system(size: 12.5, weight: .medium))
                            Text(template.subtitle).font(.system(size: 10)).foregroundStyle(CodexTheme.tertiary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                    }
                    .padding(12)
                    .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(CodexTheme.border) }
                }
                .buttonStyle(.plain)
            }
            Text("模板只绑定当前项目的真实资料；缺少 PDF 或数据时，节点会明确报告，不会生成虚构结果。")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.tertiary)
        }
        .padding(20)
        .frame(width: 520)
        .background(CodexTheme.background)
    }
}

enum WorkflowValueText {
    static func render(_ value: WorkflowValue) -> String {
        switch value.payload {
        case .text(let text), .markdown(let text), .json(let text):
            return String(text.prefix(12_000))
        case .boolean(let flag): return flag ? "true" : "false"
        case .number(let number): return String(number)
        case .none: return "none"
        case .paperRefs(let ids): return ids.map(\.uuidString).joined(separator: "\n")
        case .datasetRefs(let ids): return ids.map(\.uuidString).joined(separator: "\n")
        case .fileRefs(let files):
            return files.map { "\($0.fileName)\n\($0.relativePath) · \($0.byteCount) bytes" }.joined(separator: "\n\n")
        case .citations(let citations):
            return citations.map { "[\($0.locator)] \($0.title)\n\($0.excerpt)" }.joined(separator: "\n\n")
        case .table(let table):
            var lines = [table.headers.joined(separator: "\t")]
            lines.append(contentsOf: table.rows.prefix(100).map { $0.joined(separator: "\t") })
            if table.truncated { lines.append("[仅显示前 100 行，共 \(table.totalRowCount) 行]") }
            return lines.joined(separator: "\n")
        }
    }
}

struct WorkflowRunHistoryView: View {
    @Environment(WorkspaceStore.self) private var workspaceStore
    let store: WorkflowStore
    var execution: WorkflowExecutionViewModel?
    var onReplay: ((UUID) throws -> Void)?
    @State private var presentedCheckpoint: WorkflowCheckpointRequest?
    @State private var historicalRun: WorkflowRun?
    @State private var replayError: String?
    @State private var pendingReplayID: UUID?
    @State private var replayWarning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("运行记录").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("\(store.snapshot.runSummaries.count) 次").font(.system(size: 10.5)).foregroundStyle(CodexTheme.tertiary)
            }
            .padding(18)
            Divider().overlay(CodexTheme.border)

            if let execution, let checkpoint = execution.pendingCheckpoint {
                Button {
                    presentedCheckpoint = checkpoint
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "hand.raised.fill").foregroundStyle(CodexTheme.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("检查点等待补充：\(checkpoint.title)").font(.system(size: 11.5))
                            Text("运行 \(checkpoint.runID.uuidString.prefix(8)) · 提交后仅继续绑定的节点与下游").font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                        }
                        Spacer()
                        CodexButton(title: "处理", style: .primary, compact: true) {
                            presentedCheckpoint = checkpoint
                        }
                    }
                    .padding(10)
                    .background(CodexTheme.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.orange.opacity(0.28)) }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }

            if let execution, !execution.pendingApprovals.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("等待批准的工作流写入")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CodexTheme.orange)
                    ForEach(execution.pendingApprovals, id: \.toolCallID) { approval in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(approval.displayTitle).font(.system(size: 11.5))
                                Text(approval.summary).font(.system(size: 10)).foregroundStyle(CodexTheme.secondary)
                            }
                            Spacer()
                            CodexButton(title: "拒绝", compact: true) {
                                execution.resolveApproval(nodeID: UUID(uuidString: approval.toolCallID), approvalID: approval.id, executionID: approval.action?.executionID, approved: false)
                            }
                            CodexButton(title: "批准一次", style: .primary, compact: true) {
                                execution.resolveApproval(nodeID: UUID(uuidString: approval.toolCallID), approvalID: approval.id, executionID: approval.action?.executionID, approved: true)
                            }
                        }
                        .padding(10)
                        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
                    }
                }
                .padding(16)
                Divider().overlay(CodexTheme.border)
            }

            if store.snapshot.runSummaries.isEmpty && execution?.pendingApprovals.isEmpty != false {
                CodexEmptyPanel(symbol: "clock.arrow.circlepath", title: "暂无运行记录", message: "运行工作流后，状态、耗时与产物会保存在这里。")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.snapshot.runSummaries) { run in
                            HStack(spacing: 11) {
                                Circle().fill(statusColor(run.status)).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(run.workflowName).font(.system(size: 11.5))
                                    Text(run.startedAt, style: .date).font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
                                }
                                Spacer()
                                Text(run.status == .interrupted ? "已中断" : run.status.rawValue)
                                    .font(.system(size: 10))
                                    .foregroundStyle(run.status == .interrupted ? CodexTheme.orange : CodexTheme.secondary)
                                Button("查看") {
                                    historicalRun = try? store.loadRun(id: run.id)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5))
                                .foregroundStyle(CodexTheme.accent)
                                if [.interrupted, .failed, .cancelled].contains(run.status) {
                                    Button("从此重放") { requestReplay(run.id) }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(CodexTheme.accent)
                                        .disabled(execution?.isRunning == true)
                                        .help("创建新运行 ID，复用有效缓存；不会恢复原进程中的模型流或等待")
                                }
                            }
                            .padding(11)
                            .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background(CodexTheme.background)
        .sheet(item: $presentedCheckpoint) { request in
            WorkflowCheckpointPanel(
                request: request,
                onResolve: { decision in
                    execution?.resolveCheckpoint(nodeID: request.nodeID, decision: decision)
                    presentedCheckpoint = nil
                },
                onDefer: { presentedCheckpoint = nil }
            )
            .environment(workspaceStore)
        }
        .sheet(item: $historicalRun) { run in
            WorkflowHistoricalRunView(run: run)
        }
        .alert("无法重放", isPresented: Binding(
            get: { replayError != nil },
            set: { if !$0 { replayError = nil } }
        )) {
            Button("知道了", role: .cancel) { replayError = nil }
        } message: {
            Text(replayError ?? "运行记录不可用")
        }
        .confirmationDialog(
            "从已完成节点重放？",
            isPresented: Binding(
                get: { pendingReplayID != nil },
                set: { if !$0 { pendingReplayID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("创建新的重放尝试") {
                guard let id = pendingReplayID else { return }
                pendingReplayID = nil
                do { try onReplay?(id) } catch { replayError = error.localizedDescription }
            }
            Button("取消", role: .cancel) { pendingReplayID = nil }
        } message: {
            Text(replayWarning ?? "这会创建新的运行 ID，并复用参数和上游值仍有效的已完成节点。文献检索、模型生成和写入节点可能产生新的外部调用或副作用，不会被假设为可安全重放。未完成的检查点会重新等待，而不是恢复旧等待。")
        }
    }

    private func requestReplay(_ id: UUID) {
        do {
            let run = try store.loadRun(id: id)
            let sideEffectNodes = run.nodeStates.filter { state in
                guard state.status != .succeeded else { return false }
                let kind = run.workflowSnapshot.node(state.nodeID)?.kind ?? ""
                return ["literature_search", "note_approval", "agent_analysis", "dataset_analysis", "chemistry_descriptors"].contains(kind)
            }
            if !sideEffectNodes.isEmpty {
                replayWarning = "有 \(sideEffectNodes.count) 个模型、检索、计算或写入节点未完成，重放会重新执行并可能产生新的外部调用或写入请求。已完成节点只有在缓存有效时才复用；检查点会重新等待。"
            } else {
                replayWarning = nil
            }
            pendingReplayID = id
        } catch {
            replayError = error.localizedDescription
        }
    }

    private func statusColor(_ status: WorkflowRunStatus) -> Color {
        switch status {
        case .succeeded: CodexTheme.green
        case .running: CodexTheme.blue
        case .failed: Color.red
        case .cancelled, .interrupted: CodexTheme.tertiary
        case .queued: CodexTheme.orange
        }
    }
}

private struct WorkflowHistoricalRunView: View {
    let run: WorkflowRun
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.workflowName).font(.system(size: 14, weight: .semibold))
                    Text("运行 \(run.id.uuidString)")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.plain)
            }
            if let error = run.error {
                Text(error)
                    .font(.system(size: 9.5))
                    .foregroundStyle(run.status == .interrupted ? CodexTheme.orange : CodexTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(run.nodeStates) { state in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(run.workflowSnapshot.node(state.nodeID)?.title ?? "节点")
                                    .font(.system(size: 10.5, weight: .medium))
                                Spacer()
                                Text(statusText(state.status))
                                    .font(.system(size: 9))
                                    .foregroundStyle(CodexTheme.secondary)
                                if state.cacheHit {
                                    Text("缓存命中")
                                        .font(.system(size: 8))
                                        .foregroundStyle(CodexTheme.green)
                                }
                            }
                            Text(state.detail).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                            if let decision = state.checkpoint?.decision {
                                Text(decision.stopped ? "检查点已停止" : "检查点指导：\(decision.instruction)")
                                    .font(.system(size: 9))
                                    .foregroundStyle(CodexTheme.secondary)
                                if !decision.materials.isEmpty {
                                    Text(decision.materials.map { "\($0.kind.displayName)：\($0.title)" }.joined(separator: " · "))
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                            } else if state.status == .interrupted, state.checkpoint != nil {
                                Text("旧等待已失效；请创建新的重放尝试，检查点会重新等待。")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(CodexTheme.orange)
                            }
                            ForEach(Array(state.outputs.keys.sorted()), id: \.self) { port in
                                if let value = state.outputs[port] {
                                    Text("\(port) · \(value.summary)")
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(CodexTheme.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 570, height: 540)
        .background(CodexTheme.background)
    }

    private func statusText(_ status: WorkflowNodeStatus) -> String {
        switch status {
        case .idle: "待配置"
        case .queued: "等待"
        case .running: "运行中"
        case .succeeded: "完成"
        case .failed: "失败"
        case .skipped: "跳过"
        case .awaitingApproval: "待批准"
        case .awaitingCheckpoint: "待补充"
        case .cancelled: "取消"
        case .interrupted: "已中断"
        }
    }
}

/// Pre-run confirmation sheet (Coze-style "试运行"): shows validation issues,
/// editable input parameters for every node, and the model about to be used.
/// Cancel leaves the workflow untouched; Run applies edits then starts.
/// 自然语言生成步骤链的输入框。模型不可用时仍会走本地关键词规划。
struct WorkflowStepComposerView: View {
    @Binding var prompt: String
    let isGenerating: Bool
    let message: String?
    let onGenerate: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15))
                    .foregroundStyle(CodexTheme.accent)
                Text("用一句话描述研究流程")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("关闭", action: onCancel)
                    .buttonStyle(.plain)
                    .foregroundStyle(CodexTheme.secondary)
            }

            Text("例如：检索近三年钙钛矿稳定性文献，提取方法与结论，做一张对比表并生成报告。")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.tertiary)

            TextField("描述你想完成的研究…", text: $prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(3...6)
                .padding(11)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(CodexTheme.border) }
                .disabled(isGenerating)

            if let message {
                Text(message)
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("生成后每一步都可以改标题、说明和参数；连线仍按端口类型校验。")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
                Button("取消", action: onCancel)
                Button(isGenerating ? "生成中…" : "生成步骤", systemImage: "wand.and.stars", action: onGenerate)
                    .buttonStyle(.borderedProminent)
                    .disabled(isGenerating || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(CodexTheme.background)
    }
}

struct WorkflowRunPanelView: View {
    @Environment(\.dismiss) private var dismiss

    let workflow: ResearchWorkflow
    let issues: [WorkflowValidationIssue]
    let modelSummary: String
    let onApplyEdits: ([UUID: [String: WorkflowParameterValue]]) -> Void
    let onRun: () -> Void

    @State private var edits: [UUID: [String: WorkflowParameterValue]] = [:]

    private struct EditableParameter: Identifiable {
        let nodeID: UUID
        let nodeTitle: String
        let key: String
        let value: WorkflowParameterValue
        var id: String { "\(nodeID.uuidString).\(key)" }
    }

    private var editableParameters: [EditableParameter] {
        workflow.nodes.flatMap { node in
            node.parameters
                .filter { !WorkflowParameterLabels.panelHiddenKeys.contains($0.key) }
                .sorted { $0.key < $1.key }
                .map { key, value in
                    EditableParameter(nodeID: node.id, nodeTitle: node.title, key: key, value: value)
                }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(CodexTheme.text)
                Text("试运行：\(workflow.name)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CodexTheme.text)
                Spacer()
                Text("\(workflow.nodes.count) 节点 · \(workflow.edges.count) 连线")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider().overlay(CodexTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !issues.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Label("发现 \(issues.count) 个问题，修复后才能运行", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(CodexTheme.orange)
                            ForEach(issues) { issue in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(issue.nodeID.map { nodeTitle($0) } ?? "工作流")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(CodexTheme.secondary)
                                        .frame(minWidth: 76, alignment: .leading)
                                    Text(issue.message)
                                        .font(.system(size: 10))
                                        .foregroundStyle(CodexTheme.secondary)
                                }
                                .padding(.leading, 4)
                            }
                        }
                        .padding(11)
                        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 7))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        CodexSectionLabel(text: "输入参数")
                        if editableParameters.isEmpty {
                            Text("该工作流没有可调参数，将按节点当前配置运行。")
                                .font(.system(size: 10))
                                .foregroundStyle(CodexTheme.tertiary)
                        } else {
                            let grouped = Dictionary(grouping: editableParameters, by: \.nodeID)
                            ForEach(grouped.keys.sorted(by: { lhs, rhs in
                                (workflow.nodes.firstIndex { $0.id == lhs } ?? 0) < (workflow.nodes.firstIndex { $0.id == rhs } ?? 0)
                            }), id: \.self) { nodeID in
                                let params = grouped[nodeID] ?? []
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(params.first?.nodeTitle ?? nodeTitle(nodeID))
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(CodexTheme.text)
                                    ForEach(params) { param in
                                        parameterEditor(param)
                                    }
                                }
                                .padding(10)
                                .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }

                    if !modelSummary.isEmpty {
                        HStack(spacing: 7) {
                            Image(systemName: "cpu")
                                .font(.system(size: 10))
                                .foregroundStyle(CodexTheme.tertiary)
                            Text(modelSummary)
                                .font(.system(size: 10))
                                .foregroundStyle(CodexTheme.secondary)
                        }
                    }
                }
                .padding(18)
            }

            Divider().overlay(CodexTheme.border)

            HStack {
                Text("运行期间可随时停止；节点完成后可查看输入输出与产物。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
                CodexButton(title: "取消", action: { dismiss() })
                CodexButton(title: "运行", systemImage: "play.fill", style: .primary) {
                    if !edits.isEmpty { onApplyEdits(edits) }
                    onRun()
                    dismiss()
                }
                .disabled(!issues.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
        }
        .frame(width: 620, height: 560)
        .background(CodexTheme.background)
    }

    @ViewBuilder
    private func parameterEditor(_ param: EditableParameter) -> some View {
        let label = WorkflowParameterLabels.name(param.key)
        switch resolvedValue(param) {
        case .string(let text):
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                TextField("", text: stringBinding(param, fallback: text), axis: .vertical)
                    .lineLimit(2...8)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(8)
                    .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            }
        case .int(let number):
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                TextField("", value: intBinding(param, fallback: number), format: .number)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(8)
                    .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            }
        case .bool(let flag):
            Toggle(label, isOn: boolBinding(param, fallback: flag))
                .font(.system(size: 10.5))
                .toggleStyle(.checkbox)
        case .stringArray(let items):
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                TextField("", text: arrayBinding(param, fallback: items))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(8)
                    .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            }
        case .double(let number):
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                TextField("", value: doubleBinding(param, fallback: number), format: .number)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(8)
                    .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            }
        }
    }

    private func resolvedValue(_ param: EditableParameter) -> WorkflowParameterValue {
        edits[param.nodeID]?[param.key] ?? param.value
    }

    private func stringBinding(_ param: EditableParameter, fallback: String) -> Binding<String> {
        Binding(
            get: {
                if case .string(let text) = resolvedValue(param) { return text }
                return fallback
            },
            set: { edits[param.nodeID, default: [:]][param.key] = .string($0) }
        )
    }

    private func intBinding(_ param: EditableParameter, fallback: Int) -> Binding<Int> {
        Binding(
            get: {
                if case .int(let number) = resolvedValue(param) { return number }
                return fallback
            },
            set: { edits[param.nodeID, default: [:]][param.key] = .int($0) }
        )
    }

    private func boolBinding(_ param: EditableParameter, fallback: Bool) -> Binding<Bool> {
        Binding(
            get: {
                if case .bool(let flag) = resolvedValue(param) { return flag }
                return fallback
            },
            set: { edits[param.nodeID, default: [:]][param.key] = .bool($0) }
        )
    }

    private func arrayBinding(_ param: EditableParameter, fallback: [String]) -> Binding<String> {
        Binding(
            get: {
                if case .stringArray(let items) = resolvedValue(param) { return items.joined(separator: ", ") }
                return fallback.joined(separator: ", ")
            },
            set: { raw in
                let items = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                edits[param.nodeID, default: [:]][param.key] = .stringArray(items)
            }
        )
    }

    private func doubleBinding(_ param: EditableParameter, fallback: Double) -> Binding<Double> {
        Binding(
            get: {
                if case .double(let number) = resolvedValue(param) { return number }
                return fallback
            },
            set: { edits[param.nodeID, default: [:]][param.key] = .double($0) }
        )
    }

    private func nodeTitle(_ id: UUID) -> String {
        workflow.nodes.first { $0.id == id }?.title ?? "未知节点"
    }
}
