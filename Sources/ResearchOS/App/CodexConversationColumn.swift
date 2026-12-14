import SwiftUI
import AppKit

struct CodexConversationColumn: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(AgentRunHistoryStore.self) private var runHistory
    @Environment(\.labCrewReduceMotion) private var reduceMotion

    let conversation: AgentConversation?
    let runtime: AgentRuntime?
    var mission: ResearchMission?
    var missionDirectory: URL?
    var onPreviewArtifact: ((MissionArtifact, URL) -> Void)?

    @Binding var prompt: String
    let selectedProject: ResearchProject?
    let selectedPaperCount: Int
    let selectedDatasetCount: Int
    let selectedPaperIDs: [UUID]
    let selectedDatasetIDs: [UUID]
    @Binding var canvasReferences: [CanvasContextReference]
    @Binding var showingResourcePicker: Bool
    @Binding var showingModelSettings: Bool
    @Binding var approvalMode: String
    @Binding var composerMode: String
    @Binding var deliverables: MissionDeliverableSelection
    var workspaceName = "工作区"
    var onChooseWorkspace: (() -> Void)?

    let onSend: () -> Void
    let onNewConversation: () -> Void
    var onSendToCanvas: ((String) -> Void)?
    /// Forks a new branch at the turn owning this message and regenerates it.
    var onForkMessage: ((UUID) -> Void)?
    @FocusState private var focused: Bool
    @State private var preflightPacket: AgentContextPacket?
    @State private var showingInterruptedRetryConfirm = false

    private var interruptedRun: AgentRunRecord? {
        guard let id = conversation?.id, !(runtime?.isRunning ?? false) else { return nil }
        return runHistory.latestInterruptedRun(for: id)
    }

    private var hasMessages: Bool {
        !(conversation?.messages.isEmpty ?? true)
    }

    private var runState: AgentRunState? {
        runtime?.state(for: conversation?.id)
    }

    /// 运行中与待审批都保持 `isRunning == true`，此时发送箭头会变成停止按钮。
    /// 文本框仍需允许继续输入草稿，但不能把草稿当作新消息提交。
    private var isBusy: Bool {
        runState?.isRunning ?? false
    }

    private var currentApproval: PendingApproval? {
        runState?.activeApproval
    }

    /// The last assistant/tool turn is retryable only after an error,
    /// cancellation or an interrupted request. Normal completed replies do
    /// not show "again"; branching covers redoing those intentionally.
    private var lastTurnFailed: Bool {
        if let error = runState?.errorMessage, !error.isEmpty { return true }
        return lastAssistantMessageContent.hasPrefix("请求中断：")
    }

    private var lastAssistantMessageID: UUID? {
        conversation?.messages.last(where: { $0.role == .assistant })?.id
    }

    private var lastAssistantMessageContent: String {
        conversation?.messages.last(where: { $0.role == .assistant })?.content ?? ""
    }

    private func activity(for message: AgentMessage, in conversation: AgentConversation) -> AgentTurnActivity {
        if message.role == .tool {
            return AgentTurnActivity(orphanTools: [AgentActivityBuilder.standalone(message: message)])
        }
        return AgentActivityBuilder.activity(
            for: message,
            in: conversation.messages,
            reasoningVisible: store.settings.showReasoning
        )
    }

    private func artifactsAfter(_ message: AgentMessage) -> [MissionArtifact] {
        guard message.role == .assistant else { return [] }
        // Only the final assistant message of a turn owns the result card.
        // Intermediate tool-call messages must not repeat the same files.
        if let messages = conversation?.messages,
           let index = messages.firstIndex(where: { $0.id == message.id }) {
            var cursor = messages.index(after: index)
            while cursor < messages.endIndex && messages[cursor].role != .user {
                if messages[cursor].role == .assistant { return [] }
                cursor = messages.index(after: cursor)
            }
        }
        var matching: [MissionArtifact] = []
        if let mission {
            let turnID = MissionArtifactLibrary.turnID(forAssistantMessageID: message.id, in: conversation?.messages ?? [])
            matching.append(contentsOf: MissionArtifactLibrary.artifacts(
                for: turnID,
                conversationID: conversation?.id,
                in: mission
            ))
        }
        matching.append(contentsOf: MissionArtifactLibrary.workspaceArtifacts(
            for: turnAssistantMessages(endingAt: message.id),
            workspaceRoot: store.supportDirectory
        ))
        var seen = Set<String>()
        return matching.filter { artifact in
            let source = artifact.relativePath.hasPrefix("Artifacts/") ? "workspace" : "mission"
            return seen.insert(source + ":" + artifact.relativePath).inserted
        }
    }

    private func savedNotes(for message: AgentMessage) -> [AgentArtifact] {
        guard message.role == .assistant else { return [] }
        let messages = turnAssistantMessages(endingAt: message.id)
        let ids = SavedNoteLocator.artifactIDs(in: messages.flatMap { $0.toolCalls.map(\.result) })
        return agentStore.snapshot.artifacts.filter { ids.contains($0.id) }
    }

    private func turnAssistantMessages(endingAt assistantID: UUID) -> [AgentMessage] {
        guard let messages = conversation?.messages,
              let index = messages.firstIndex(where: { $0.id == assistantID }) else { return [] }
        var start = index
        while start > messages.startIndex {
            let previous = messages.index(before: start)
            if messages[previous].role == .user { break }
            start = previous
        }
        return Array(messages[start...index]).filter { $0.role == .assistant }
    }

    private func copyWholeConversation() {
        guard let conversation else { return }
        var lines = ["# \(conversation.title)", ""]
        for message in conversation.messages {
            switch message.role {
            case .user:
                lines.append("## 用户")
                lines.append("")
                lines.append(message.content)
                lines.append("")
            case .assistant where !message.content.isEmpty:
                lines.append("## Aetheris")
                lines.append("")
                lines.append(message.content)
                lines.append("")
            case .tool:
                let name = message.toolName ?? "工具"
                lines.append("<details><summary>\(name)</summary>")
                lines.append("")
                lines.append("```")
                lines.append(message.content)
                lines.append("```")
                lines.append("")
                lines.append("</details>")
                lines.append("")
            default:
                break
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    private var otherPendingApprovals: [PendingApproval] {
        guard let runtime else { return [] }
        return runtime.pendingApprovals.filter { $0.conversationID != conversation?.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !otherPendingApprovals.isEmpty {
                otherApprovalsInbox
            }
            if let interruptedRun {
                InterruptedRunBanner(
                    run: interruptedRun,
                    onRetry: { showingInterruptedRetryConfirm = true },
                    onDismiss: { runHistory.dismissInterruptedRun(interruptedRun.id) }
                )
            }
            if hasMessages, let conversation {
                messageList(conversation)
            } else {
                emptyState
            }
            composerArea
        }
        .background(CodexTheme.background)
        .sheet(item: $preflightPacket) { packet in
            AgentContextPacketView(packet: packet, isPreflight: true)
        }
        .confirmationDialog(
            "重新执行上次中断的任务？",
            isPresented: $showingInterruptedRetryConfirm,
            titleVisibility: .visible
        ) {
            Button("重新执行") { retryInterruptedTurn() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清理最后一条提问之后的不完整回复与工具消息，再重新生成。此前已经批准并写入的笔记、数据操作不会回滚，可能重复执行。")
        }
    }

    private func retryInterruptedTurn() {
        guard var conversation, let runtime,
              let profile = agentStore.selectedProfile else { return }
        let removed = InterruptedTurnCleaner.trimIncompleteTail(&conversation)
        if removed > 0 { agentStore.update(conversation) }
        let context = AgentContext(
            projectID: conversation.projectID ?? selectedProject?.id,
            paperIDs: Array(selectedPaperIDs),
            datasetIDs: Array(selectedDatasetIDs),
            canvasReferences: canvasReferences
        )
        runtime.regenerate(conversation: conversation, context: context, profile: profile)
    }

    private var otherApprovalsInbox: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(otherPendingApprovals) { approval in
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("其他对话有待批准操作：\(approval.displayTitle)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(CodexTheme.secondary)
                        Text("工具 \(approval.toolCallID) · 仅批准一次")
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    Spacer()
                    Button("前往处理") {
                        guard agentStore.snapshot.conversations.contains(where: { $0.id == approval.conversationID }) else { return }
                        agentStore.snapshot.selectedConversationID = approval.conversationID
                        agentStore.save()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(CodexTheme.accent)
                    .font(.system(size: 10.5))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
            }
        }
        .padding(.vertical, 5)
        .background(CodexTheme.orange.opacity(0.07))
        .overlay(alignment: .bottom) { Divider().overlay(CodexTheme.border) }
    }

    private var emptyState: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    Spacer(minLength: 24)
                    VStack(spacing: 0) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(CodexTheme.text)
                            .frame(width: 58, height: 58)
                            .background(CodexTheme.hover, in: RoundedRectangle(cornerRadius: 16))
                            .overlay { RoundedRectangle(cornerRadius: 16).stroke(CodexTheme.border) }

                        Text("今天想研究什么？")
                            .font(.system(size: 29, weight: .regular, design: .default))
                            .foregroundStyle(CodexTheme.text)
                            .padding(.top, 25)

                        Text(selectedProject == nil ? "选择一个研究项目开始" : "在 \(selectedProject?.name ?? "当前项目") 中工作")
                            .font(.system(size: 13))
                            .foregroundStyle(CodexTheme.secondary)
                            .padding(.top, 8)

                        VStack(spacing: 0) {
                            composer
                            workspaceSelector
                        }
                        .frame(maxWidth: 760)
                        .padding(.horizontal, 32)
                        .padding(.top, 30)

                        if store.settings.showSuggestedPrompts {
                            HStack(spacing: 8) {
                                suggestion("总结所选论文的共同方法")
                                suggestion("检查实验数据质量")
                                suggestion("根据项目笔记列出下一步")
                            }
                            .padding(.top, 16)
                        }
                    }
                    // Equal flexible spacers plus this fixed bottom reserve
                    // move the whole welcome group about 48 pt above center.
                    Spacer(minLength: 24)
                    Color.clear.frame(height: 96)
                }
                .frame(minHeight: max(470, geometry.size.height))
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func suggestion(_ text: String) -> some View {
        Button {
            prompt = text
            focused = true
        } label: {
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
        }
        .buttonStyle(.plain)
    }

    private func messageList(_ conversation: AgentConversation) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    let orphanToolIDs = Set(AgentActivityBuilder.orphanToolMessages(in: conversation.messages).map(\.id))
                    HStack(spacing: 7) {
                        Image(systemName: "circle.dotted")
                            .font(.system(size: 10))
                        Text(conversation.title)
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(CodexTheme.tertiary)
                    .padding(.bottom, 4)

                    ForEach(conversation.messages.filter { message in
                        if message.role == .tool {
                            return orphanToolIDs.contains(message.id)
                        }
                        return !message.content.isEmpty || !message.toolCalls.isEmpty || message.reasoningContent?.isEmpty == false
                    }) { message in
                        CodexMessageRow(
                            message: message,
                            papers: store.papers,
                            activity: activity(for: message, in: conversation),
                            showActivity: store.settings.showAgentActivity,
                            expandToolDetails: store.settings.expandToolDetails,
                            onImportLiterature: { items in
                                guard let project = selectedProject else {
                                    return "请先在侧栏选择一个研究项目。"
                                }
                                do {
                                    let result = try store.importLiterature(items, projectID: project.id)
                                    if result.added == 0 {
                                        return "全部 \(result.skipped) 条已在文献库中。"
                                    }
                                    return "已入库 \(result.added) 条，跳过重复 \(result.skipped) 条。"
                                } catch {
                                    return "入库失败：\(error.localizedDescription)"
                                }
                            },
                            onSendToCanvas: onSendToCanvas,
                            onForkMessage: { messageID in
                                onForkMessage?(messageID)
                            },
                            onCopyConversation: copyWholeConversation,
                            artifacts: artifactsAfter(message),
                            savedNotes: savedNotes(for: message),
                            artifactDirectory: missionDirectory,
                            workspaceRoot: store.supportDirectory,
                            onPreviewArtifact: onPreviewArtifact,
                            canRetry: message.id == lastAssistantMessageID && lastTurnFailed,
                            actionsEnabled: !(runState?.isRunning ?? false)
                        )
                            .id(message.id)
                    }

                    if let plan = conversation.plan {
                        AgentPlanCard(
                            plan: plan,
                            steps: runState?.steps ?? [],
                            isRunning: runState?.isRunning ?? false,
                            onSave: { edited in
                                var updatedConversation = conversation
                                do {
                                    try AgentPlanEngine.revise(edited, plan: &updatedConversation.plan!)
                                    agentStore.update(updatedConversation)
                                } catch {
                                    runtime?.state(for: conversation.id)?.errorMessage = error.localizedDescription
                                }
                            }
                        )
                        .id("conversation-plan")
                    }

                    if let runState, runState.isRunning {
                        let liveActivity = AgentActivityBuilder.liveActivity(state: runState)
                        if store.settings.showAgentActivity && !liveActivity.isEmpty {
                            AgentTurnActivityView(
                                activity: liveActivity,
                                showsDetailsByDefault: true,
                                expandToolDetails: store.settings.expandToolDetails,
                                onImportLiterature: nil
                            )
                            .padding(.leading, 36)
                            .id("live-activity")
                        }
                        if !runState.streamingText.isEmpty {
                            streamingMessage(runState.streamingText)
                                .id("streaming")
                        } else {
                            AgentLiveActivityIndicator(title: AgentActivityBuilder.phaseTitle(state: runState))
                                .id("live-phase")
                        }
                    }
                }
                .padding(.horizontal, 38)
                .padding(.vertical, 25)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: conversation.messages.count) { _, _ in
                if let last = conversation.messages.last {
                    if reduceMotion {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    } else {
                        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            .onChange(of: runState?.streamingText) { _, _ in
                if runState?.conversationID == conversation.id {
                    proxy.scrollTo("streaming", anchor: .bottom)
                }
            }
        }
    }

    private func streamingMessage(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            agentMark
            VStack(alignment: .leading, spacing: 7) {
                Text("Aetheris")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodexTheme.secondary)
                CitationText(text: text, papers: store.papers)
                    .font(.system(size: 12.5))
                    .foregroundStyle(CodexTheme.text)
            }
            Spacer(minLength: 0)
        }
    }

    private var composerArea: some View {
        VStack(spacing: 0) {
            if hasMessages {
                VStack(spacing: 0) {
                    composer
                    workspaceSelector
                }
                .frame(maxWidth: 820)
                .padding(.horizontal, 30)
                .padding(.bottom, 8)
            }
            if let error = runState?.errorMessage {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(error).lineLimit(3)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.orange)
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 34)
                .padding(.bottom, 7)
            }
            if let approval = currentApproval, let conversationID = conversation?.id {
                CodexApprovalCard(
                    approval: approval,
                    toolName: approval.action.map { action in
                        switch action.kind {
                        case .datasetAnalysis: "analyze_dataset"
                        case .chemistry: "chemistry_descriptors"
                        case .literatureSearch: "search_literature"
                        case .note: "propose_research_note"
                        case .readFile: "read_file"
                        case .fileWrite: "write_file"
                        case .command: "exec_command"
                        }
                    } ?? "propose_research_note",
                    projectName: approval.note.flatMap { note in store.projects.first { $0.id == note.projectID }?.name },
                    targetPath: approval.note.flatMap { note in store.projects.first { $0.id == note.projectID }.map { "工作区 workspace.json · 项目笔记「\($0.name)」" } }
                        ?? approval.workspaceProposal?.targetPath.map { "工作区相对路径：\($0)" },
                    isResolving: runState?.isResolvingApproval == true,
                    resolvingDecision: runState?.resolvingDecision,
                    respond: { approved in
                        runtime?.resolveApproval(
                            conversationID: conversationID,
                            toolCallID: approval.toolCallID,
                            approvalID: approval.id,
                            approved: approved,
                            dangerousConfirmed: false
                        )
                    },
                    respondWithDangerConfirmation: { approved, dangerousConfirmed in
                        runtime?.resolveApproval(
                            conversationID: conversationID,
                            toolCallID: approval.toolCallID,
                            approvalID: approval.id,
                            approved: approved,
                            dangerousConfirmed: dangerousConfirmed
                        )
                    }
                )
                .frame(maxWidth: 760)
                .padding(.horizontal, 30)
                .padding(.bottom, 9)
            }

            if !hasMessages {
                EmptyView()
            } else {
                Text("Agent 可能出错。请核对引用；写入操作需要你的确认。")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary.opacity(0.8))
                    .padding(.bottom, 10)
            }
        }
    }

    private var deliverableMenu: some View {
        Menu {
            ForEach(MissionDeliverable.allCases) { item in
                let enabled = deliverables.items.contains(item)
                Button {
                    if enabled {
                        deliverables.items.remove(item)
                    } else {
                        deliverables.items.insert(item)
                    }
                } label: {
                    Label(item.title, systemImage: enabled ? "checkmark.circle.fill" : "circle")
                }
            }
            Divider()
            Text("检索记录、来源、主张—证据矩阵、引文与核验状态始终生成。")
            Button("只保留证据链") {
                deliverables.items = []
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 10))
                Text(deliverables.items.isEmpty ? "仅证据链" : "交付 \(deliverables.items.count) 项")
                    .font(.system(size: 10.5))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 6.5, weight: .semibold))
            }
            .foregroundStyle(CodexTheme.secondary)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("选择最终产物；证据链始终保留。未勾选的网页、PPT 或代码包不会生成。")
        .accessibilityLabel("科研交付物")
    }

    private var workspaceSelector: some View {
        HStack(spacing: 14) {
            Label("本地", systemImage: "display")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.secondary)
            Button {
                onChooseWorkspace?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                    Text(workspaceName)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 6.5, weight: .semibold))
                }
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("选择或新建工作区文件夹；切换会保存并停止当前运行")
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(CodexTheme.faintFill)
        .overlay(alignment: .top) { Divider().overlay(CodexTheme.border.opacity(0.55)) }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !canvasReferences.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(canvasReferences) { reference in
                        HStack(spacing: 7) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 9.5))
                                .foregroundStyle(CodexTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(reference.title)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(CodexTheme.text)
                                    .lineLimit(1)
                                Text(referenceSubtitle(reference))
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundStyle(CodexTheme.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button {
                                canvasReferences.removeAll { $0.id == reference.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("移除这条画布引用")
                            .accessibilityLabel("移除画布引用 \(reference.title)")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.top, 10)
            }

            TextField(isBusy ? "任务运行中，可继续输入，结束后再发送…" : "向科研 Agent 提问…", text: $prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(CodexTheme.text)
                .lineLimit(1...7)
                .focused($focused)
                .onSubmit {
                    // 运行中按 Return 不能清空并吞掉草稿；保留文本，等本轮结束再发送。
                    guard ComposerSubmissionPolicy.canSubmit(prompt: prompt, isRunning: isBusy) else { return }
                    onSend()
                }
                .help(isBusy ? "当前任务仍在运行或等待审批；结束后即可发送" : "按 Return 发送")
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 6)

            HStack(spacing: 10) {
                Button { showingResourcePicker = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(CodexTheme.secondary)
                        .frame(width: 28, height: 28)
                        .background(CodexTheme.hover, in: Circle())
                }
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .help("添加论文或数据集")

                Menu {
                    Button {
                        composerMode = "chat"
                    } label: {
                        Label("答疑模式", systemImage: composerMode == "chat" ? "checkmark" : "bubble.left.and.bubble.right")
                    }
                    Button {
                        composerMode = "research"
                    } label: {
                        Label("科研工作模式", systemImage: composerMode == "research" ? "checkmark" : "point.3.connected.trianglepath.dotted")
                    }
                    Divider()
                    Button {
                        approvalMode = "manual"
                    } label: {
                        Label("手动审批", systemImage: approvalMode == "manual" ? "checkmark" : "hand.raised")
                    }
                    Button {
                        approvalMode = "automatic"
                    } label: {
                        Label("自动审批", systemImage: approvalMode == "automatic" ? "checkmark" : "checkmark.shield")
                    }
                    Divider()
                    Text("自动审批仅覆盖当前项目内的笔记、数据统计与分子计算；越权资料仍会被拒绝。")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: composerMode == "research" ? "point.3.connected.trianglepath.dotted" : "bubble.left.and.bubble.right")
                            .font(.system(size: 10))
                        Text(composerMode == "research" ? "科研工作" : "答疑")
                            .font(.system(size: 10.5))
                        Text("·")
                            .foregroundStyle(CodexTheme.tertiary)
                        Image(systemName: approvalMode == "manual" ? "hand.raised" : "checkmark.shield")
                            .font(.system(size: 10))
                        Text(approvalMode == "manual" ? "手动审批" : "自动审批")
                            .font(.system(size: 10.5))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 6.5, weight: .semibold))
                    }
                    .foregroundStyle(CodexTheme.secondary)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("选择 Agent 对研究笔记和固定数据分析的审批方式")
                .accessibilityLabel("Agent 操作审批方式")

                if composerMode == "research" {
                    deliverableMenu
                }

                if selectedPaperCount + selectedDatasetCount > 0 {
                    Button { showingResourcePicker = true } label: {
                        Label("资料 \(selectedPaperCount + selectedDatasetCount)", systemImage: "paperclip")
                            .labelStyle(CodexComposerLabel())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    preflightPacket = AgentContextBuilder.make(
                        context: AgentContext(
                            projectID: selectedProject?.id,
                            paperIDs: selectedPaperIDs,
                            datasetIDs: selectedDatasetIDs,
                            canvasReferences: canvasReferences
                        ),
                        prompt: prompt,
                        store: store,
                        conversationID: conversation?.id
                    )
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看发送前上下文：资源范围、画布引用和字符预算")
                .accessibilityLabel("查看本次上下文")

                Spacer()

                ModelPickerControl(showingModelSettings: $showingModelSettings)

                if runState?.isRunning == true {
                    Button { runtime?.cancel(conversationID: conversation?.id) } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(CodexTheme.text)
                            .frame(width: 29, height: 29)
                            .background(CodexTheme.selected, in: Circle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onSend) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(canSend ? CodexTheme.background : CodexTheme.tertiary)
                            .frame(width: 29, height: 29)
                            .background(canSend ? CodexTheme.text : CodexTheme.strongBorder, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(.horizontal, 11)
            .padding(.bottom, 10)
        }
        .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(focused ? CodexTheme.accent.opacity(0.55) : CodexTheme.border, lineWidth: focused ? 1 : 0.5)
        }
        .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { focused = true }
        }
    }

    private var canSend: Bool {
        ComposerSubmissionPolicy.canSubmit(prompt: prompt, isRunning: isBusy)
    }

    private func referenceSubtitle(_ reference: CanvasContextReference) -> String {
        var parts: [String] = ["\(reference.content.count) 字"]
        if let nodeID = reference.source.nodeID {
            parts.append("节点 \(nodeID.uuidString.prefix(8))")
        }
        if let portID = reference.source.portID {
            parts.append(portID)
        }
        if let runID = reference.source.runID {
            parts.append("运行 \(runID.uuidString.prefix(8))")
        }
        return parts.joined(separator: " · ")
    }

    private var agentMark: some View {
        Image(systemName: "chevron.left.forwardslash.chevron.right")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(CodexTheme.text)
            .frame(width: 25, height: 25)
            .overlay {
                RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.strongBorder)
            }
    }
}

private struct CodexComposerLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 10))
            configuration.title.font(.system(size: 10.5))
            Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
        }
        .foregroundStyle(CodexTheme.secondary)
    }
}

extension NSTextView {
    /// 当前 first responder 文本视图中的选中文本；无选中时返回 nil。
    static func aetherisSelectedText() -> String? {
        guard let view = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        let range = view.selectedRange()
        let source = view.string as NSString
        guard range.location != NSNotFound,
              range.length > 0,
              NSMaxRange(range) <= source.length else { return nil }
        let text = source.substring(with: range)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

struct CodexMessageRow: View {
    let message: AgentMessage
    let papers: [Paper]
    var activity = AgentTurnActivity()
    var showActivity = true
    var expandToolDetails = false
    var onImportLiterature: (([LiteratureReference]) -> String)?
    var onSendToCanvas: ((String) -> Void)?
    var onForkMessage: ((UUID) -> Void)?
    var onCopyConversation: (() -> Void)?
    var artifacts: [MissionArtifact] = []
    var savedNotes: [AgentArtifact] = []
    var artifactDirectory: URL?
    var workspaceRoot: URL?
    var onPreviewArtifact: ((MissionArtifact, URL) -> Void)?
    /// "again" is offered only for the last message of a failed/interrupted turn.
    var canRetry = false
    var actionsEnabled = true
    @State private var isHovered = false
    @State private var didCopy = false
    @State private var didShare = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            rowContent
            if showsActions {
                messageActions
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)
            }
            if message.role == .assistant, !savedNotes.isEmpty {
                SavedResearchNotesSection(notes: savedNotes)
                    .padding(.leading, 36)
                    .padding(.top, 2)
            }
            if message.role == .assistant, !artifacts.isEmpty {
                MissionArtifactTurnSection(
                    artifacts: artifacts,
                    directory: artifactDirectory,
                    workspaceRoot: workspaceRoot,
                    onPreview: onPreviewArtifact
                )
                .padding(.leading, 36)
                .padding(.top, 2)
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering }
        }
    }

    private var showsActions: Bool {
        message.role == .user || message.role == .assistant
    }

    private var copyText: String {
        message.content
    }

    private var messageActions: some View {
        HStack(spacing: 2) {
            // 1. copy this message
            messageAction(systemImage: didCopy ? "checkmark" : "doc.on.doc", help: "复制内容") {
                copyToPasteboard(copyText)
                withAnimation { didCopy = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                    withAnimation { didCopy = false }
                }
            }
            // 2. again: only after a failed/interrupted turn
            if canRetry && actionsEnabled {
                messageAction(systemImage: "arrow.clockwise", help: "重试这一轮（在新分支中）") {
                    onForkMessage?(message.id)
                }
            }
            // 3. fork: always available when the conversation is idle
            if actionsEnabled {
                messageAction(
                    systemImage: "arrow.triangle.branch",
                    help: "从此分叉：新建分支会话并重新生成这一轮"
                ) {
                    onForkMessage?(message.id)
                }
            }
            // 4. share: copies a Markdown transcript of the whole conversation
            messageAction(systemImage: didShare ? "checkmark" : "square.and.arrow.up", help: "分享：复制完整对话为 Markdown") {
                onCopyConversation?()
                withAnimation { didShare = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                    withAnimation { didShare = false }
                }
            }
            // 5. more
            Menu {
                if let onSendToCanvas, !message.content.isEmpty {
                    Button("在画布中继续") { onSendToCanvas(message.content) }
                }
                Button("复制这条消息") { copyToPasteboard(copyText) }
                Button("针对选中内容提问") {
                    let selected = NSTextView.aetherisSelectedText() ?? message.content
                    NotificationCenter.default.post(
                        name: .aetherisAskSelection,
                        object: nil,
                        userInfo: ["text": selected, "messageID": message.id]
                    )
                }
                if let onCopyConversation {
                    Button("复制整段对话（Markdown）") { onCopyConversation() }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(CodexTheme.secondary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
            if didCopy {
                Text("已复制")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                    .padding(.leading, 2)
                    .transition(.opacity)
            } else if didShare {
                Text("对话已复制")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                    .padding(.leading, 2)
                    .transition(.opacity)
            }
        }
        .padding(.leading, message.role == .user ? 0 : 36)
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func messageAction(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(CodexTheme.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
                .background(isHovered ? CodexTheme.hover.opacity(0.7) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private var rowContent: some View {
        if message.role == .tool {
            AgentTurnActivityView(
                activity: activity,
                expandToolDetails: expandToolDetails,
                onImportLiterature: onImportLiterature
            )
            .padding(.leading, 36)
        } else if message.role == .user {
            HStack {
                Spacer(minLength: 70)
                Text(message.content)
                    .font(.system(size: 12.5))
                    .textSelection(.enabled)
                    .lineSpacing(3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(CodexTheme.selected.opacity(0.82), in: RoundedRectangle(cornerRadius: 13))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13).stroke(CodexTheme.border)
                    }
            }
        } else {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(CodexTheme.text)
                    .frame(width: 25, height: 25)
                    .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.strongBorder) }

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Text(message.authorName ?? "Aetheris")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CodexTheme.secondary)
                        if let role = message.authorRole {
                            Text(role)
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundStyle(CodexTheme.tertiary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(CodexTheme.subtleFill, in: Capsule())
                        }
                    }
                    if !activity.isEmpty && showActivity {
                        AgentTurnActivityView(
                            activity: activity,
                            expandToolDetails: expandToolDetails,
                            onImportLiterature: onImportLiterature
                        )
                    }
                    if message.content.isEmpty && !message.toolCalls.isEmpty && activity.isRunning {
                        Text("正在执行任务…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    } else if !message.content.isEmpty {
                        CitationText(text: message.content, papers: papers)
                            .font(.system(size: 12.5))
                            .foregroundStyle(CodexTheme.text)
                            .lineSpacing(4)
                    }

                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct CodexToolResultMessage: View {
    let message: AgentMessage
    var onImportLiterature: (([LiteratureReference]) -> String)?
    @State private var expanded = false
    @State private var importFeedback: String?

    private var firstMeaningfulLine: String {
        message.content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "暂无结果"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { expanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "terminal")
                        .font(.system(size: 9.5))
                    Text(message.toolName ?? "工具")
                        .font(.system(size: 10, design: .monospaced))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .foregroundStyle(CodexTheme.tertiary)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(message.content)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
                .lineLimit(expanded ? 24 : 3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, expanded ? 4 : 0)

            if !expanded && message.content.count > 180 {
                Button("展开完整结果") {
                    withAnimation(.easeOut(duration: 0.16)) { expanded = true }
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(CodexTheme.accent)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }

            if let items = message.literatureItems, !items.isEmpty, let onImport = onImportLiterature {
                HStack(spacing: 8) {
                    Button {
                        importFeedback = onImport(items)
                    } label: {
                        Label("入库到项目（\(items.count) 条）", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(CodexTheme.accent)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .accessibilityLabel("把 \(items.count) 条检索题录导入当前项目文献库")
                    if let importFeedback {
                        Text(importFeedback)
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct CodexToolCallRow: View {
    let call: AgentToolCall
    @State private var expanded = false

    private var statusColor: Color {
        switch call.status {
        case .completed: CodexTheme.green
        case .failed: .red
        case .rejected: CodexTheme.tertiary
        case .awaitingApproval: CodexTheme.orange
        case .running: CodexTheme.blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 9))
                        .foregroundStyle(statusColor)
                    Text(call.name)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                ForEach(Array(call.fileChanges.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(change.operation.title) · \(change.relativePath)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(change.operation == .delete ? Color.red : CodexTheme.green)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(change.unifiedDiff)
                                .font(.system(size: 9, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(maxHeight: 180)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CodexTheme.pressedFill)
                }
                if let result = call.result {
                    Text(result)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                        .lineLimit(24)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CodexTheme.pressedFill)
                }
            }
        }
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
    }

    private var statusSymbol: String {
        switch call.status {
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .rejected: "xmark.circle"
        case .awaitingApproval: "hourglass.circle.fill"
        case .running: "arrow.triangle.2.circlepath"
        }
    }
}

struct CodexApprovalCard: View {
    let approval: PendingApproval
    let toolName: String
    let projectName: String?
    let targetPath: String?
    let isResolving: Bool
    let resolvingDecision: Bool?
    let respond: (Bool) -> Void
    var respondWithDangerConfirmation: ((Bool, Bool) -> Void)? = nil
    @State private var expanded = false
    @State private var dangerousConfirmed = false

    private var approvalKind: ResearchApprovalKind { approval.kind }
    private var approvedButtonTitle: String {
        switch approvalKind {
        case .readFile: "批准本次读取"
        case .fileWrite: "批准一次并写入"
        case .command: "批准一次并运行"
        default: approvalKind == .note ? "批准一次并保存" : "批准一次并运行"
        }
    }

    private var approvalTitle: String {
        switch approvalKind {
        case .note: "请求写入研究笔记"
        case .datasetAnalysis: "允许分析本地数据集？"
        case .chemistry: "允许计算分子描述符？"
        case .literatureSearch: "允许发送文献检索查询？"
        case .readFile: "允许读取这个工作区位置？"
        case .fileWrite: "允许写入工作区文件？"
        case .command: "允许执行白名单命令？"
        }
    }

    private var dangerousConfirmationText: String {
        switch approvalKind {
        case .literatureSearch:
            "我确认本次查询词可能包含研究思路或未发表信息，同意发送到图示外部服务；不会上传 PDF、项目文件或 API Key。"
        default:
            "我已核对完整命令/变更，确认执行这次覆盖、删除或代码运行；不可撤销操作已自行备份。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Label(approvalTitle, systemImage: approvalKind == .literatureSearch ? "network" : "checkmark.shield.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(CodexTheme.orange)
                Spacer()
                Text(toolName)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            Text(approval.summary)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
            if let destination = approval.action?.destination {
                Label("将向 \(destination) 发送本次查询；不会上传工作区文件。", systemImage: "network")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.orange)
            }
            if let projectName {
                Text("目标项目：\(projectName)")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            if let targetPath {
                Text("写入位置：\(targetPath)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                    .lineLimit(2)
            }
            if approval.requiresDangerousConfirmation {
                Toggle(isOn: $dangerousConfirmed) {
                    Text(dangerousConfirmationText)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.orange)
                }
                .toggleStyle(.checkbox)
                .disabled(isResolving)
            }
            if let proposal = approval.workspaceProposal {
                if expanded {
                    ScrollView {
                        Text(proposal.reviewText)
                            .font(.system(size: 9.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 210)
                    .padding(8)
                    .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 6))
                }
            } else if expanded, let note = approval.note {
                ScrollView {
                    Text(note.content)
                        .font(.system(size: 10.5))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
                .padding(8)
                .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                if approval.note != nil || approval.workspaceProposal != nil {
                    Button(expanded ? "收起内容" : "审阅完整内容") { expanded.toggle() }
                        .buttonStyle(.plain)
                    .foregroundStyle(CodexTheme.accent)
                        .font(.system(size: 10.5))
                        .disabled(isResolving)
                }
                Spacer()
                if isResolving {
                    ProgressView().controlSize(.mini)
                    Text(resolvingDecision == true
                         ? (approvalKind == .note ? "正在批准并写入…" : "正在执行…")
                         : "正在拒绝…")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.tertiary)
                        .padding(.trailing, 4)
                }
                CodexButton(title: "拒绝", compact: true) {
                    respondWithDangerConfirmation?(false, dangerousConfirmed) ?? respond(false)
                }
                    .disabled(isResolving)
                    .opacity(isResolving ? 0.45 : 1)
                CodexButton(
                    title: isResolving && resolvingDecision == true ? "处理中…" : approvedButtonTitle,
                    style: .primary,
                    compact: true
                ) {
                    respondWithDangerConfirmation?(true, dangerousConfirmed) ?? respond(true)
                }
                    .disabled(isResolving || (approval.requiresDangerousConfirmation && !dangerousConfirmed))
                    .opacity(isResolving ? 0.55 : 1)
            }
        }
        .padding(12)
        .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(CodexTheme.orange.opacity(0.28)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-approval-\(approval.toolCallID)")
    }
}
