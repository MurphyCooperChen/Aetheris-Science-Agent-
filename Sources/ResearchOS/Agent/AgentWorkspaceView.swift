import SwiftUI

private enum AgentRightTab: String, CaseIterable, Identifiable {
    case plan = "任务"
    case citations = "引用"
    case artifacts = "产物"
    case audit = "审计"
    var id: String { rawValue }
}

struct AgentWorkspaceView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(WindowManager.self) private var windows
    @State private var runtime: AgentRuntime?

    @State private var selectedProjectID: UUID?
    @State private var selectedPaperIDs: Set<UUID> = []
    @State private var selectedDatasetIDs: Set<UUID> = []
    @State private var prompt = ""
    @State private var rightTab: AgentRightTab = .plan
    @State private var showingModelSettings = false
    @State private var showingResourcePicker = false
    @State private var showingLegacyApps = false
    @State private var citationTarget: CitationTarget?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @FocusState private var composerFocused: Bool

    private var conversation: AgentConversation? {
        agentStore.selectedConversation
    }

    private var context: AgentContext {
        AgentContext(
            projectID: selectedProjectID,
            paperIDs: Array(selectedPaperIDs),
            datasetIDs: Array(selectedDatasetIDs)
        )
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            resourceSidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 310)
        } detail: {
            HSplitView {
                conversationColumn
                    .frame(minWidth: 430, idealWidth: 620)
                rightPanel
                    .frame(minWidth: 260, idealWidth: 320, maxWidth: 420)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                HStack(spacing: 10) {
                    Menu {
                        ForEach(store.projects) { project in
                            Button(project.name) { selectedProjectID = project.id }
                        }
                    } label: {
                        Label(selectedProject?.name ?? "选择研究项目", systemImage: "folder")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Divider().frame(height: 16)

                    Button {
                        showingResourcePicker = true
                    } label: {
                        Label("上下文 \(selectedPaperIDs.count + selectedDatasetIDs.count)", systemImage: "paperclip")
                    }
                    .help("选择论文与数据集")

                    Spacer()

                    Button {
                        showingModelSettings = true
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(agentStore.selectedProfile == nil ? Color.orange : Color.green)
                                .frame(width: 6, height: 6)
                            Text(agentStore.selectedProfile?.modelID ?? "配置模型")
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.borderless)

                    Button {
                        _ = agentStore.createConversation(projectID: selectedProjectID)
                        prompt = ""
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .help("新建会话 (⌘N)")
                }
                .frame(minWidth: 520)
            }
        }
        .sheet(isPresented: $showingModelSettings) {
            ModelSettingsView()
                .environment(agentStore)
        }
        .sheet(isPresented: $showingResourcePicker) {
            ContextPickerView(
                selectedPaperIDs: $selectedPaperIDs,
                selectedDatasetIDs: $selectedDatasetIDs,
                projectID: selectedProjectID
            )
            .environment(store)
        }
        .sheet(isPresented: $showingLegacyApps) {
            LegacyResourceHubView()
                .environment(store)
                .environment(windows)
        }
        .sheet(item: $citationTarget) { target in
            CitationReaderView(target: target)
                .environment(store)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let target = CitationRenderer.parse(url) else { return .systemAction }
            citationTarget = target
            return .handled
        })
        .onReceive(NotificationCenter.default.publisher(for: .researchOSShowModelSettings)) { _ in
            showingModelSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSNewConversation)) { _ in
            _ = agentStore.createConversation(projectID: selectedProjectID)
            prompt = ""
        }
        .onAppear {
            if runtime == nil {
                runtime = AgentRuntime(store: store, agentStore: agentStore)
            }
            if selectedProjectID == nil {
                selectedProjectID = conversation?.projectID ?? store.projects.first?.id
            }
            if let conversation {
                selectedPaperIDs = Set(conversation.paperIDs)
                selectedDatasetIDs = Set(conversation.datasetIDs)
            }
            if agentStore.selectedProfile == nil {
                showingModelSettings = true
            }
        }
        .onChange(of: conversation?.id) { _, _ in
            if let conversation {
                selectedProjectID = conversation.projectID ?? selectedProjectID
                selectedPaperIDs = Set(conversation.paperIDs)
                selectedDatasetIDs = Set(conversation.datasetIDs)
            }
        }
    }

    private var selectedProject: ResearchProject? {
        store.projects.first { $0.id == selectedProjectID }
    }

    private var resourceSidebar: some View {
        List {
            Section("研究空间") {
                Button {
                    showingLegacyApps = true
                } label: {
                    Label("项目 / 文献 / 数据管理", systemImage: "square.grid.2x2")
                }
                .buttonStyle(.plain)

                Button {
                    rightTab = .artifacts
                } label: {
                    Label("笔记与产物", systemImage: "doc.text")
                }
                .buttonStyle(.plain)
            }

            Section("当前上下文") {
                if let project = selectedProject {
                    Label(project.name, systemImage: "folder.fill")
                        .foregroundStyle(.primary)
                } else {
                    Text("未选择项目")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.papers.filter { selectedPaperIDs.contains($0.id) }) { paper in
                    Label(paper.title, systemImage: paper.fileName == nil ? "doc.text" : "doc.richtext")
                        .lineLimit(2)
                        .font(.caption)
                }
                ForEach(store.datasets.filter { selectedDatasetIDs.contains($0.id) }) { dataset in
                    Label(dataset.name, systemImage: "tablecells")
                        .lineLimit(1)
                        .font(.caption)
                }
                Button("选择资料…") { showingResourcePicker = true }
                    .font(.caption)
            }

            Section("会话历史") {
                ForEach(agentStore.snapshot.conversations) { item in
                    Button {
                        agentStore.snapshot.selectedConversationID = item.id
                        agentStore.save()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .lineLimit(1)
                            Text(item.updatedAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("删除会话", role: .destructive) {
                            agentStore.deleteConversation(id: item.id)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    showingModelSettings = true
                } label: {
                    Label("模型设置", systemImage: "gearshape")
                }
                Spacer()
                Button {
                    _ = agentStore.createConversation(projectID: selectedProjectID)
                    prompt = ""
                } label: {
                    Image(systemName: "plus")
                }
                .help("新建会话")
            }
            .padding(12)
        }
    }

    private var conversationColumn: some View {
        VStack(spacing: 0) {
            if let conversation, !conversation.messages.isEmpty {
                messageList(conversation)
            } else {
                newConversationEmptyState
            }
            composer
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var newConversationEmptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "atom")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text("今天想研究什么？")
                .font(.largeTitle.weight(.semibold))
            Text("选择项目和资料，让 Agent 读取证据、比较方法、检查数据，并在你确认后保存研究笔记。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 10) {
                suggestionChip("总结所选论文的共同方法")
                suggestionChip("比较这些研究的数据集与局限")
                suggestionChip("根据项目笔记列出下一步实验")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func suggestionChip(_ text: String) -> some View {
        Button(text) {
            prompt = text
            composerFocused = true
        }
        .buttonStyle(.bordered)
        .font(.caption)
    }

    private func messageList(_ conversation: AgentConversation) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(conversation.messages) { message in
                        AgentMessageRow(message: message, papers: store.papers)
                            .id(message.id)
                    }
                    if let runtime, runtime.isRunning,
                       runtime.activeConversationID == conversation.id,
                       !runtime.streamingText.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "atom")
                                .font(.callout)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24, height: 24)
                            CitationText(text: runtime.streamingText, papers: store.papers)
                                .font(.callout)
                                .overlay(alignment: .bottomTrailing) {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 6, height: 6)
                                        .opacity(0.75)
                                        .offset(x: 8, y: 2)
                                }
                            Spacer(minLength: 0)
                        }
                        .id("streaming-\(conversation.id.uuidString)")
                    } else if let runtime, runtime.isRunning,
                              runtime.activeConversationID == conversation.id {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在分析资料并规划步骤…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 36)
                    }
                }
                .padding(20)
            }
            .onChange(of: conversation.messages.count) { _, _ in
                if let last = conversation.messages.last {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let runtime, let error = runtime.errorMessage,
               runtime.errorConversationID == conversation?.id {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let approval = runtime?.pendingApproval,
               approval.conversationID == conversation?.id,
               let note = approval.note {
                ApprovalCard(approval: approval, projectName: note.projectID.flatMap { id in
                    store.projects.first { $0.id == id }?.name
                }) { approved in
                    runtime?.resolveApproval(approved: approved)
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    showingResourcePicker = true
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .help("添加研究上下文")

                TextField("向科研 Agent 提问…", text: $prompt, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .onSubmit(send)

                if runtime?.isRunning == true {
                    Button {
                        runtime?.cancel()
                    } label: {
                        Image(systemName: "stop.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("取消任务")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(prompt.trimmingCharacters(in: .whitespaces).isEmpty ? Color.secondary : Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(prompt.trimmingCharacters(in: .whitespaces).isEmpty || agentStore.selectedProfile == nil)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("发送 (⌘↩)")
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(0.12))
            }

            Text("Agent 可能出错。请核对引用；写入操作需要你的确认。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .padding(.top, 8)
    }

    private func send() {
        guard let profile = agentStore.selectedProfile else {
            showingModelSettings = true
            return
        }
        guard let runtime else { return }
        if conversation == nil {
            _ = agentStore.createConversation(projectID: selectedProjectID)
        }
        guard let conversation else { return }
        let text = prompt
        prompt = ""
        rightTab = .plan
        runtime.send(prompt: text, conversation: conversation, context: context, profile: profile)
    }

    private var rightPanel: some View {
        VStack(spacing: 0) {
            Picker("检查器", selection: $rightTab) {
                ForEach(AgentRightTab.allCases) { tab in
                    Text("\(tab.rawValue) \(badge(for: tab))").tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(12)

            Divider()

            ScrollView {
                switch rightTab {
                case .plan: taskPanel
                case .citations: citationsPanel
                case .artifacts: artifactsPanel
                case .audit: auditPanel
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
    }

    private func badge(for tab: AgentRightTab) -> String {
        switch tab {
        case .plan: "\(runtime?.activeConversationID == conversation?.id ? runtime?.steps.count ?? 0 : 0)"
        case .citations: "\(conversation?.citations.count ?? 0)"
        case .artifacts: "\(agentStore.snapshot.artifacts.count)"
        case .audit: "\(agentStore.snapshot.audit.count)"
        }
    }

    @ViewBuilder
    private var taskPanel: some View {
        if let runtime, runtime.activeConversationID == conversation?.id, !runtime.steps.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(runtime.steps) { step in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: stepSymbol(step.status))
                            .foregroundStyle(stepColor(step.status))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.title).font(.callout.weight(.medium))
                            Text(step.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(16)
        } else {
            ContentUnavailableView("尚未执行任务", systemImage: "checklist", description: Text("Agent 的读取步骤和写入审批会显示在这里。"))
        }
    }

    private func stepSymbol(_ status: ToolCallStatus) -> String {
        switch status {
        case .running: "arrow.triangle.2.circlepath"
        case .completed: "checkmark.circle.fill"
        case .awaitingApproval: "hourglass.circle.fill"
        case .rejected: "xmark.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func stepColor(_ status: ToolCallStatus) -> Color {
        switch status {
        case .running: .accentColor
        case .completed: .green
        case .awaitingApproval: .orange
        case .rejected: .secondary
        case .failed: .red
        }
    }

    @ViewBuilder
    private var citationsPanel: some View {
        if let citations = conversation?.citations, !citations.isEmpty {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(citations) { citation in
                    Button {
                        guard let paperID = citation.paperID else { return }
                        citationTarget = CitationTarget(
                            paperID: paperID,
                            page: CitationRenderer.pageNumber(from: citation.locator),
                            locator: citation.locator
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(citation.title).font(.caption.weight(.semibold)).lineLimit(2)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(citation.locator).font(.caption2).foregroundStyle(Color.accentColor)
                            Text(citation.excerpt)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(5)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(citation.paperID == nil)
                    .help(citation.paperID == nil ? "该引用没有关联论文" : "在 PDF 中打开此页")
                }
            }
            .padding(12)
        } else {
            ContentUnavailableView("暂无引用", systemImage: "quote.opening", description: Text("读取 PDF 后，页码与摘录会出现在这里。"))
        }
    }

    @ViewBuilder
    private var artifactsPanel: some View {
        if !agentStore.snapshot.artifacts.isEmpty {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(agentStore.snapshot.artifacts) { artifact in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(artifact.title, systemImage: "doc.text.fill")
                            .font(.callout.weight(.medium))
                        Text(artifact.createdAt, style: .date)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(artifact.content)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(6)
                    }
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(12)
        } else {
            ContentUnavailableView("暂无产物", systemImage: "doc.text", description: Text("批准保存的研究笔记和报告会出现在这里。"))
        }
    }

    @ViewBuilder
    private var auditPanel: some View {
        if !agentStore.snapshot.audit.isEmpty {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(agentStore.snapshot.audit.prefix(100)) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(event.action).font(.caption.weight(.semibold))
                            Spacer()
                            if let approved = event.approved {
                                Image(systemName: approved ? "checkmark.circle" : "xmark.circle")
                                    .foregroundStyle(approved ? Color.green : Color.secondary)
                            }
                        }
                        Text(event.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                        Text(event.date, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(10)
                }
            }
            .padding(12)
        } else {
            ContentUnavailableView("暂无审计记录", systemImage: "clock.arrow.circlepath", description: Text("工具错误、写入审批和任务状态会记录在这里。"))
        }
    }
}

private struct AgentMessageRow: View {
    let message: AgentMessage
    let papers: [Paper]

    var body: some View {
        if message.role == .tool {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(message.toolName ?? "工具")
                    .font(.caption.monospaced())
                Text(message.content)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.leading, 34)
        } else {
            HStack(alignment: .top, spacing: 10) {
                if message.role == .assistant {
                    Image(systemName: "atom")
                        .font(.callout)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24, height: 24)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 8) {
                    if message.role == .user {
                        Text(message.content)
                            .font(.callout)
                            .textSelection(.enabled)
                            .padding(12)
                            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        CitationText(text: message.content, papers: papers)
                            .font(.callout)
                    }

                    ForEach(message.toolCalls) { call in
                        HStack(spacing: 7) {
                            Image(systemName: call.status == .completed ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                                .foregroundStyle(call.status == .completed ? Color.green : Color.accentColor)
                            Text(call.name)
                                .font(.caption2.monospaced())
                            if let result = call.result {
                                Text(result)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(7)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Spacer(minLength: 0)
                if message.role == .user {
                    Image(systemName: "person.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ApprovalCard: View {
    let approval: PendingApproval
    let projectName: String?
    let respond: (Bool) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(approval.title, systemImage: "lock.shield.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text(approval.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let projectName {
                Label("目标项目：\(projectName)", systemImage: "folder")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button(expanded ? "收起内容" : "审阅草稿") { expanded.toggle() }
                .buttonStyle(.link)
                .font(.caption)
            if expanded {
                approvalDraft
            }
            HStack {
                Spacer()
                Button("拒绝") { respond(false) }
                    .keyboardShortcut(.escape, modifiers: [])
                Button("批准并保存") { respond(true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.3))
        }
    }

    private var approvalDraft: some View {
        ScrollView {
            Text(approval.note?.content ?? approval.summary)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 160)
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct ContextPickerView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedPaperIDs: Set<UUID>
    @Binding var selectedDatasetIDs: Set<UUID>
    let projectID: UUID?

    private var papers: [Paper] {
        store.papers.filter { projectID == nil || $0.projectID == projectID || selectedPaperIDs.contains($0.id) }
    }

    private var datasets: [ResearchDataset] {
        store.datasets.filter { projectID == nil || $0.projectID == projectID || selectedDatasetIDs.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("选择研究上下文").font(.title3.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            List {
                Section("论文") {
                    if papers.isEmpty { Text("当前项目没有关联文献").foregroundStyle(.secondary) }
                    ForEach(papers) { paper in
                        Toggle(isOn: Binding(
                            get: { selectedPaperIDs.contains(paper.id) },
                            set: { value in
                                if value { selectedPaperIDs.insert(paper.id) } else { selectedPaperIDs.remove(paper.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(paper.title)
                                Text(paper.fileName == nil ? "仅题录，无 PDF" : "可读取 PDF 文本")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("数据集") {
                    if datasets.isEmpty { Text("当前项目没有关联数据集").foregroundStyle(.secondary) }
                    ForEach(datasets) { dataset in
                        Toggle(isOn: Binding(
                            get: { selectedDatasetIDs.contains(dataset.id) },
                            set: { value in
                                if value { selectedDatasetIDs.insert(dataset.id) } else { selectedDatasetIDs.remove(dataset.id) }
                            }
                        )) {
                            Text("\(dataset.name) · \(dataset.rowCount) 行")
                        }
                    }
                }
            }
            .frame(minHeight: 360)
            Divider()
            HStack {
                Button("清空选择") {
                    selectedPaperIDs.removeAll()
                    selectedDatasetIDs.removeAll()
                }
                Spacer()
                Text("未选择时，Agent 可读取当前项目关联资料")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .frame(width: 560, height: 520)
    }
}

struct LegacyResourceHubView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var app: AppID = .projects

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("资源", selection: $app) {
                    Label("项目", systemImage: "folder").tag(AppID.projects)
                    Label("文献", systemImage: "books.vertical").tag(AppID.library)
                    Label("数据", systemImage: "tablecells").tag(AppID.data)
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
                Spacer()
                Button("完成") { dismiss() }
            }
            .padding(12)
            Divider()
            Group {
                switch app {
                case .projects: ProjectsApp()
                case .library: LibraryApp()
                case .data: DataApp()
                default: ProjectsApp()
                }
            }
        }
        .frame(width: 1040, height: 680)
    }
}
