import SwiftUI
import AppKit

enum SidebarListGroup: Hashable {
    case workflows, papers, missions, looseConversations
    case projectConversations(UUID)

    static let limit = 12

    var title: String {
        switch self {
        case .workflows: "工作流"
        case .papers: "论文"
        case .missions: "任务"
        case .looseConversations, .projectConversations: "对话"
        }
    }

    var accessibilityID: String {
        switch self {
        case .workflows: "workflows"
        case .papers: "papers"
        case .missions: "missions"
        case .looseConversations: "loose-conversations"
        case .projectConversations(let id): "project-\(id.uuidString)"
        }
    }
}

struct SidebarListExpansionButton: View {
    let group: SidebarListGroup
    let total: Int
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        if total > SidebarListGroup.limit {
            Button(action: action) {
                Text(expanded ? "收起\(group.title)列表" : "查看全部 \(total) 个\(group.title)")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 20)
            .accessibilityIdentifier("sidebar.showAll.\(group.accessibilityID)")
        }
    }
}

struct CodexSidebar: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    var cloudAccount: CloudSessionCoordinator? = nil
    @AppStorage("AetherisAccountDisplayName") private var localAccountName = "本地研究者"
    @State private var showingLogoutConfirmation = false
    @State private var showingReportCopied = false
    @State private var expandedLists: Set<SidebarListGroup> = []

    @Binding var selectedProjectID: UUID?
    @Binding var mainMode: CodexMainMode
    @Binding var showingResources: Bool
    @Binding var showingSearch: Bool
    @Binding var showingWorkflowUnavailable: Bool
    @Binding var showingWorkflowTemplates: Bool

    let workflows: [ResearchWorkflow]
    let selectedWorkflowID: UUID?
    var papers: [ResearchPaper] = []
    var selectedPaperID: UUID?
    var onSelectPaper: (UUID) -> Void = { _ in }
    var onNewPaper: () -> Void = {}
    var missions: [ResearchMission] = []
    var selectedMissionID: UUID?
    var onSelectMission: (UUID) -> Void = { _ in }
    var pendingApprovals: [PendingApproval] = []
    var onOpenApproval: (UUID) -> Void = { _ in }
    var onOpenGeneralSettings: () -> Void = {}
    let onNewConversation: () -> Void
    var onOpenTeams: () -> Void = {}
    let onSelectConversation: (UUID) -> Void
    let onRenameConversation: (UUID) -> Void
    let onMoveConversation: (UUID) -> Void
    let onDeleteConversation: (UUID) -> Void
    let onDuplicateConversation: (UUID) -> Void
    let onNewWorkflow: () -> Void
    let onSelectWorkflow: (UUID) -> Void
    let onRenameWorkflow: (UUID) -> Void
    let onMoveWorkflow: (UUID) -> Void
    let onDeleteWorkflow: (UUID) -> Void
    let onDuplicateWorkflow: (UUID) -> Void
    let onNewTask: (UUID) -> Void
    let onRenameProject: (UUID) -> Void
    let onDeleteProject: (UUID) -> Void
    var onShowFiles: () -> Void = {}
    var onShowRoadmap: () -> Void = {}
    var onHideSidebar: () -> Void = {}
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    /// Current workspace call order: papers before project bindings.
    init(
        cloudAccount: CloudSessionCoordinator? = nil,
        papers: [ResearchPaper] = [],
        selectedPaperID: UUID? = nil,
        onSelectPaper: @escaping (UUID) -> Void = { _ in },
        onNewPaper: @escaping () -> Void = {},
        selectedProjectID: Binding<UUID?>,
        mainMode: Binding<CodexMainMode>,
        showingResources: Binding<Bool>,
        showingSearch: Binding<Bool>,
        showingWorkflowUnavailable: Binding<Bool>,
        showingWorkflowTemplates: Binding<Bool>,
        workflows: [ResearchWorkflow],
        selectedWorkflowID: UUID?,
        missions: [ResearchMission] = [],
        selectedMissionID: UUID? = nil,
        onSelectMission: @escaping (UUID) -> Void = { _ in },
        pendingApprovals: [PendingApproval] = [],
        onOpenApproval: @escaping (UUID) -> Void = { _ in },
        onOpenGeneralSettings: @escaping () -> Void = {},
        onNewConversation: @escaping () -> Void,
        onOpenTeams: @escaping () -> Void = {},
        onSelectConversation: @escaping (UUID) -> Void,
        onRenameConversation: @escaping (UUID) -> Void,
        onMoveConversation: @escaping (UUID) -> Void,
        onDeleteConversation: @escaping (UUID) -> Void,
        onDuplicateConversation: @escaping (UUID) -> Void,
        onNewWorkflow: @escaping () -> Void,
        onSelectWorkflow: @escaping (UUID) -> Void,
        onRenameWorkflow: @escaping (UUID) -> Void,
        onMoveWorkflow: @escaping (UUID) -> Void,
        onDeleteWorkflow: @escaping (UUID) -> Void,
        onDuplicateWorkflow: @escaping (UUID) -> Void,
        onNewTask: @escaping (UUID) -> Void,
        onRenameProject: @escaping (UUID) -> Void,
        onDeleteProject: @escaping (UUID) -> Void,
        onShowFiles: @escaping () -> Void = {},
        onShowRoadmap: @escaping () -> Void = {},
        onHideSidebar: @escaping () -> Void = {},
        onQuit: @escaping () -> Void = { NSApp.terminate(nil) }
    ) {
        self.cloudAccount = cloudAccount
        self.papers = papers
        self.selectedPaperID = selectedPaperID
        self.onSelectPaper = onSelectPaper
        self.onNewPaper = onNewPaper
        _selectedProjectID = selectedProjectID
        _mainMode = mainMode
        _showingResources = showingResources
        _showingSearch = showingSearch
        _showingWorkflowUnavailable = showingWorkflowUnavailable
        _showingWorkflowTemplates = showingWorkflowTemplates
        self.workflows = workflows
        self.selectedWorkflowID = selectedWorkflowID
        self.missions = missions
        self.selectedMissionID = selectedMissionID
        self.onSelectMission = onSelectMission
        self.pendingApprovals = pendingApprovals
        self.onOpenApproval = onOpenApproval
        self.onOpenGeneralSettings = onOpenGeneralSettings
        self.onNewConversation = onNewConversation
        self.onOpenTeams = onOpenTeams
        self.onSelectConversation = onSelectConversation
        self.onRenameConversation = onRenameConversation
        self.onMoveConversation = onMoveConversation
        self.onDeleteConversation = onDeleteConversation
        self.onDuplicateConversation = onDuplicateConversation
        self.onNewWorkflow = onNewWorkflow
        self.onSelectWorkflow = onSelectWorkflow
        self.onRenameWorkflow = onRenameWorkflow
        self.onMoveWorkflow = onMoveWorkflow
        self.onDeleteWorkflow = onDeleteWorkflow
        self.onDuplicateWorkflow = onDuplicateWorkflow
        self.onNewTask = onNewTask
        self.onRenameProject = onRenameProject
        self.onDeleteProject = onDeleteProject
        self.onShowFiles = onShowFiles
        self.onShowRoadmap = onShowRoadmap
        self.onHideSidebar = onHideSidebar
        self.onQuit = onQuit
    }

    /// Legacy call order retained for older pre-paper workspace call sites.
    init(
        cloudAccount: CloudSessionCoordinator? = nil,
        selectedProjectID: Binding<UUID?>,
        mainMode: Binding<CodexMainMode>,
        showingResources: Binding<Bool>,
        showingSearch: Binding<Bool>,
        showingWorkflowUnavailable: Binding<Bool>,
        showingWorkflowTemplates: Binding<Bool>,
        workflows: [ResearchWorkflow],
        selectedWorkflowID: UUID?,
        papers: [ResearchPaper] = [],
        selectedPaperID: UUID? = nil,
        onSelectPaper: @escaping (UUID) -> Void = { _ in },
        onNewPaper: @escaping () -> Void = {},
        missions: [ResearchMission] = [],
        selectedMissionID: UUID? = nil,
        onSelectMission: @escaping (UUID) -> Void = { _ in },
        pendingApprovals: [PendingApproval] = [],
        onOpenApproval: @escaping (UUID) -> Void = { _ in },
        onOpenGeneralSettings: @escaping () -> Void = {},
        onNewConversation: @escaping () -> Void,
        onOpenTeams: @escaping () -> Void = {},
        onSelectConversation: @escaping (UUID) -> Void,
        onRenameConversation: @escaping (UUID) -> Void,
        onMoveConversation: @escaping (UUID) -> Void,
        onDeleteConversation: @escaping (UUID) -> Void,
        onDuplicateConversation: @escaping (UUID) -> Void,
        onNewWorkflow: @escaping () -> Void,
        onSelectWorkflow: @escaping (UUID) -> Void,
        onRenameWorkflow: @escaping (UUID) -> Void,
        onMoveWorkflow: @escaping (UUID) -> Void,
        onDeleteWorkflow: @escaping (UUID) -> Void,
        onDuplicateWorkflow: @escaping (UUID) -> Void,
        onNewTask: @escaping (UUID) -> Void,
        onRenameProject: @escaping (UUID) -> Void,
        onDeleteProject: @escaping (UUID) -> Void,
        onShowFiles: @escaping () -> Void = {},
        onShowRoadmap: @escaping () -> Void = {},
        onHideSidebar: @escaping () -> Void = {},
        onQuit: @escaping () -> Void = { NSApp.terminate(nil) }
    ) {
        self.init(
            cloudAccount: cloudAccount,
            papers: papers,
            selectedPaperID: selectedPaperID,
            onSelectPaper: onSelectPaper,
            onNewPaper: onNewPaper,
            selectedProjectID: selectedProjectID,
            mainMode: mainMode,
            showingResources: showingResources,
            showingSearch: showingSearch,
            showingWorkflowUnavailable: showingWorkflowUnavailable,
            showingWorkflowTemplates: showingWorkflowTemplates,
            workflows: workflows,
            selectedWorkflowID: selectedWorkflowID,
            missions: missions,
            selectedMissionID: selectedMissionID,
            onSelectMission: onSelectMission,
            pendingApprovals: pendingApprovals,
            onOpenApproval: onOpenApproval,
            onOpenGeneralSettings: onOpenGeneralSettings,
            onNewConversation: onNewConversation,
            onOpenTeams: onOpenTeams,
            onSelectConversation: onSelectConversation,
            onRenameConversation: onRenameConversation,
            onMoveConversation: onMoveConversation,
            onDeleteConversation: onDeleteConversation,
            onDuplicateConversation: onDuplicateConversation,
            onNewWorkflow: onNewWorkflow,
            onSelectWorkflow: onSelectWorkflow,
            onRenameWorkflow: onRenameWorkflow,
            onMoveWorkflow: onMoveWorkflow,
            onDeleteWorkflow: onDeleteWorkflow,
            onDuplicateWorkflow: onDuplicateWorkflow,
            onNewTask: onNewTask,
            onRenameProject: onRenameProject,
            onDeleteProject: onDeleteProject,
            onShowFiles: onShowFiles,
            onShowRoadmap: onShowRoadmap,
            onHideSidebar: onHideSidebar,
            onQuit: onQuit
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 30)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    Button(action: onNewConversation) {
                        Label("新任务", systemImage: "square.and.pencil")
                            .labelStyle(CodexSidebarLabel())
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(compact: store.settings.density == .compact)
                    .help("新建研究任务；每个任务有独立文件与右侧工作区")

                    Button { showingSearch = true } label: {
                        Label("搜索", systemImage: "magnifyingglass")
                            .labelStyle(CodexSidebarLabel())
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(compact: store.settings.density == .compact)

                    Button(action: onShowFiles) {
                        Label("资料与文件", systemImage: "folder")
                            .labelStyle(CodexSidebarLabel())
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(compact: store.settings.density == .compact)
                    .accessibilityIdentifier("sidebar.files")
                    .help("预览已导入的 PDF、数据和本轮产物；不改变资料归属")

                    Button(action: onShowRoadmap) {
                        Label("插件与 MCP", systemImage: "puzzlepiece.extension")
                            .labelStyle(CodexSidebarLabel())
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(compact: store.settings.density == .compact)
                    .help("查看当前是否支持插件、MCP 与学科工具")

                    Button(action: onShowRoadmap) {
                        HStack(spacing: 9) {
                            Image(systemName: "clock.arrow.circlepath").frame(width: 16)
                            Text("自动化")
                            Spacer()
                        }
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(compact: store.settings.density == .compact)
                    .help("查看定时任务与自动规划的当前支持范围")

                    Button {
                        showingWorkflowTemplates = true
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "point.3.connected.trianglepath.dotted").frame(width: 16)
                            Text("工作流")
                            Spacer()
                            Text("\(workflows.count)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(CodexTheme.tertiary)
                        }
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(selected: mainMode != .chat, compact: store.settings.density == .compact)
                    .contextMenu {
                        Button("新建空白工作流", action: onNewWorkflow)
                        Button("从研究模板创建") { showingWorkflowTemplates = true }
                    }

                    Button(action: onNewWorkflow) {
                        Label("新建空白工作流", systemImage: "plus.square")
                            .labelStyle(CodexSidebarLabel())
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(depth: 19, compact: store.settings.density == .compact)

                    if !pendingApprovals.isEmpty {
                        Text("待批准")
                            .codexSectionLabel()
                            .padding(.leading, 9)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                        ForEach(pendingApprovals) { approval in
                            Button {
                                onOpenApproval(approval.conversationID)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "checkmark.shield.fill")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(CodexTheme.orange)
                                    Text(agentStore.snapshot.conversations.first { $0.id == approval.conversationID }?.title ?? "研究笔记写入")
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Circle()
                                        .fill(CodexTheme.orange)
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .buttonStyle(CodexSidebarButtonStyle())
                            .codexSidebarRow(compact: store.settings.density == .compact)
                            .accessibilityLabel("前往处理待批准写入")
                        }
                    }

                    ForEach(expandedLists.contains(.workflows) ? workflows : Array(workflows.prefix(SidebarListGroup.limit))) { workflow in
                        HStack(spacing: 0) {
                            Button { onSelectWorkflow(workflow.id) } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(selectedWorkflowID == workflow.id ? CodexTheme.secondary : Color.clear)
                                        .frame(width: 4, height: 4)
                                    Text(workflow.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(CodexSidebarButtonStyle())
                            Menu {
                                workflowMenu(workflow)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 10, weight: .semibold))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("工作流 \(workflow.name) 的更多操作")
                        }
                        .codexSidebarRow(selected: selectedWorkflowID == workflow.id && mainMode != .chat, depth: 19, compact: store.settings.density == .compact)
                        .contextMenu { workflowMenu(workflow) }
                    }
                    SidebarListExpansionButton(group: .workflows, total: workflows.count, expanded: expandedLists.contains(.workflows)) {
                        toggleList(.workflows)
                    }

                    Text("SCI 论文")
                        .codexSectionLabel()
                        .padding(.leading, 9)
                        .padding(.top, 15)
                        .padding(.bottom, 5)
                    Button(action: onNewPaper) {
                        Label("新建论文全流程", systemImage: "doc.badge.plus")
                            .labelStyle(CodexSidebarLabel())
                    }
                    .buttonStyle(CodexSidebarButtonStyle())
                    .codexSidebarRow(depth: 19, compact: store.settings.density == .compact)
                    .accessibilityLabel("新建论文全流程")
                    .accessibilityIdentifier("paper.new")
                    ForEach(expandedLists.contains(.papers) ? papers : Array(papers.prefix(SidebarListGroup.limit))) { paper in
                        Button { onSelectPaper(paper.id) } label: {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(selectedPaperID == paper.id ? CodexTheme.accent : CodexTheme.green.opacity(0.65))
                                    .frame(width: 5, height: 5)
                                Text(paper.title.isEmpty ? "未命名论文" : paper.title).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(CodexSidebarButtonStyle())
                        .codexSidebarRow(selected: selectedPaperID == paper.id, depth: 19, compact: store.settings.density == .compact)
                        .help("\(paper.currentStage.title) · \(paper.artifacts.count) 个版本")
                    }
                    SidebarListExpansionButton(group: .papers, total: papers.count, expanded: expandedLists.contains(.papers)) {
                        toggleList(.papers)
                    }

                    if !missions.isEmpty {
                        Text("研究任务")
                            .codexSectionLabel()
                            .padding(.leading, 9)
                            .padding(.top, 15)
                            .padding(.bottom, 5)
                        ForEach(expandedLists.contains(.missions) ? missions : Array(missions.prefix(SidebarListGroup.limit))) { mission in
                            Button { onSelectMission(mission.id) } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(selectedMissionID == mission.id ? CodexTheme.accent : statusColor(mission.status))
                                        .frame(width: 5, height: 5)
                                    Text(mission.question).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(CodexSidebarButtonStyle())
                            .codexSidebarRow(selected: selectedMissionID == mission.id, depth: 19, compact: store.settings.density == .compact)
                            .help(mission.question)
                        }
                        SidebarListExpansionButton(group: .missions, total: missions.count, expanded: expandedLists.contains(.missions)) {
                            toggleList(.missions)
                        }
                    }

                    Text("项目")
                        .codexSectionLabel()
                        .padding(.leading, 9)
                        .padding(.top, 17)
                        .padding(.bottom, 5)

                    if store.projects.isEmpty {
                        Button { showingResources = true } label: {
                            Label("创建第一个研究项目", systemImage: "folder.badge.plus")
                                .labelStyle(CodexSidebarLabel())
                        }
                        .buttonStyle(CodexSidebarButtonStyle())
                        .codexSidebarRow(compact: store.settings.density == .compact)
                    }

                    ForEach(store.projects) { project in
                        projectSection(project)
                    }

                    let looseConversations = agentStore.snapshot.conversations.filter { $0.projectID == nil }
                    if !looseConversations.isEmpty {
                        Text("普通对话")
                            .codexSectionLabel()
                            .padding(.leading, 9)
                            .padding(.top, 15)
                            .padding(.bottom, 5)
                        ForEach(expandedLists.contains(.looseConversations) ? looseConversations : Array(looseConversations.prefix(SidebarListGroup.limit))) { conversation in
                            conversationRow(conversation)
                        }
                        SidebarListExpansionButton(group: .looseConversations, total: looseConversations.count, expanded: expandedLists.contains(.looseConversations)) {
                            toggleList(.looseConversations)
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)

            accountFooter
        }
        .background(.bar)
        .background(CodexTheme.sidebar.opacity(0.88))
    }

    private func toggleList(_ group: SidebarListGroup) {
        if expandedLists.contains(group) {
            expandedLists.remove(group)
        } else {
            expandedLists.insert(group)
        }
    }

    private var accountPresentation: AccountPresentation {
        AccountPresentation.make(
            user: cloudAccount?.isSignedIn == true ? cloudAccount?.user : nil,
            localDisplayName: localAccountName,
            credits: cloudAccount?.credits,
            creditsKnown: cloudAccount?.user != nil
        )
    }

    private var accountFooter: some View {
        VStack(spacing: 5) {
            Divider().overlay(CodexTheme.border)
            HStack(spacing: 6) {
                CodexIconButton(systemImage: "sidebar.leading", help: "隐藏左侧栏（⌃⌘S）", action: onHideSidebar)
                    .accessibilityLabel("隐藏左侧栏")
                Spacer()
                CodexIconButton(systemImage: "power", help: "退出 Aetheris（⌘Q）", action: onQuit)
                    .accessibilityLabel("退出 Aetheris")
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            Menu {
                accountIdentitySection
                Divider()
                openSettingsButton(.profile, title: "我的账户", symbol: "person.crop.circle")
                Divider()
                openSettingsButton(.appearance, title: "语言：简体中文", symbol: "globe")
                Menu {
                    ForEach(AppearanceMode.allCases) { mode in
                        Button {
                            store.settings.appearance = mode
                            CodexTheme.update(settings: store.settings)
                        } label: {
                            HStack {
                                Text(mode.rawValue)
                                if store.settings.appearance == mode { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Label("主题：\(store.settings.appearance.rawValue)", systemImage: "moon")
                }
                openSettingsButton(.general, title: "设置", symbol: "gearshape", shortcut: "⌘,")
                Button { copyDiagnostics() } label: {
                    Label("报告问题：复制脱敏诊断", systemImage: "questionmark.circle")
                }
                Divider()
                Button {
                    showingResources = true
                } label: {
                    Label("项目 / 文献 / 数据", systemImage: "square.grid.2x2")
                }
                Button(action: onShowRoadmap) {
                    Label("能力路线图", systemImage: "map")
                }
                openSettingsButton(.workspace, title: "工作区：\(store.settings.workspaceName)", symbol: "folder.badge.gearshape")
                Divider()
                Button(action: onHideSidebar) {
                    Label("隐藏侧栏", systemImage: "sidebar.leading")
                }
                Button(action: onQuit) {
                    Label("退出 Aetheris", systemImage: "power")
                }
                if accountPresentation.canLogout, cloudAccount != nil {
                    Button("退出登录", role: .destructive) { showingLogoutConfirmation = true }
                }
            } label: {
                HStack(spacing: 9) {
                    ZStack {
                        Circle().fill(CodexTheme.selected)
                        Image(systemName: accountPresentation.mode == .cloud ? "person.fill" : "atom")
                            .font(.system(size: 12))
                            .foregroundStyle(CodexTheme.secondary)
                    }
                    .frame(width: 29, height: 29)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(accountPresentation.displayName)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Text(accountPresentation.mode == .cloud ? "云端" : "内测")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(CodexTheme.green)
                                .padding(.horizontal, 4)
                                .frame(height: 14)
                                .background(CodexTheme.green.opacity(0.1), in: Capsule())
                        }
                        Text(accountPresentation.plan)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if accountPresentation.showsCredits, let credits = accountPresentation.credits {
                        Text("\(credits)")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(CodexTheme.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .overlay { Capsule().stroke(CodexTheme.border) }
                            .help("云端真实积分（服务端余额，不是本地估算）")
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 7))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .frame(height: 42)
            .help("账户、工作区、语言、主题与设置")
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .confirmationDialog("退出云端账户？", isPresented: $showingLogoutConfirmation, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Task { await cloudAccount?.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除本机登录凭证；本地任务、文件和设置不会被删除。")
        }
        .alert("诊断信息已复制", isPresented: $showingReportCopied) {
            Button("好") {}
        } message: {
            Text("不包含 API Key、会话令牌、研究正文或推理内容。")
        }
    }

    @ViewBuilder
    private var accountIdentitySection: some View {
        if let cloudAccount, cloudAccount.isSignedIn {
            Label(cloudAccount.user?.email ?? "云端账户已登录", systemImage: "person.crop.circle")
            if let credits = accountPresentation.credits {
                Text("云端积分：\(credits)")
            }
        } else {
            Label("本地模式 · 内测免费", systemImage: "person.crop.circle")
            Text("未登录云端账户；不显示或生成虚拟积分。")
        }
    }

    private func openSettingsButton(
        _ section: AetherisSettingsSection,
        title: String,
        symbol: String,
        shortcut: String? = nil
    ) -> some View {
        Button {
            NotificationCenter.default.post(name: .labCrewShowSettings, object: section)
        } label: {
            Label {
                Text("\(title)\t\(shortcut ?? "")")
            } icon: {
                Image(systemName: symbol)
            }
        }
    }

    private func copyDiagnostics() {
        let report = SettingsDiagnostics.reportText(store: store, account: cloudAccount)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        showingReportCopied = true
    }

    @ViewBuilder
    private func projectSection(_ project: ResearchProject) -> some View {
        let isProjectSelected = selectedProjectID == project.id
        HStack(spacing: 0) {
            Button {
                selectedProjectID = project.id
                showingResources = false
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .frame(width: 15)
                        .font(.system(size: 11))
                    Text(project.name)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: isProjectSelected ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(CodexTheme.tertiary)
                }
            }
            .buttonStyle(CodexSidebarButtonStyle())
            Menu {
                projectMenu(project)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("项目 \(project.name) 的更多操作")
        }
        .codexSidebarRow(
            selected: isProjectSelected,
            compact: store.settings.density == .compact,
            secondarySelection: true
        )
        .contextMenu { projectMenu(project) }

        if isProjectSelected {
            let conversations = agentStore.snapshot.conversations.filter { $0.projectID == project.id }
            if conversations.isEmpty {
                Text("暂无对话")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .padding(.leading, 31)
                    .frame(height: 25)
            } else {
                let expanded = expandedLists.contains(.projectConversations(project.id))
                ForEach(expanded ? conversations : Array(conversations.prefix(SidebarListGroup.limit))) { conversation in
                    conversationRow(conversation)
                }
                if conversations.count > SidebarListGroup.limit {
                    Button {
                        toggleList(.projectConversations(project.id))
                    } label: {
                        Text(expanded ? "收起对话列表" : "查看全部 \(conversations.count) 个对话")
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.accent)
                            .frame(minHeight: 26)
                            .padding(.leading, 31)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sidebar.showAll.project.\(project.id.uuidString)")
                }
            }
            Button {
                selectedProjectID = project.id
                onNewConversation()
            } label: {
                Label("在此项目新建对话", systemImage: "plus")
                    .labelStyle(CodexSidebarLabel())
            }
            .buttonStyle(CodexSidebarButtonStyle())
            .codexSidebarRow(depth: 19, compact: store.settings.density == .compact)
        }
    }

    private func conversationRow(_ conversation: AgentConversation) -> some View {
        HStack(spacing: 0) {
            Button { onSelectConversation(conversation.id) } label: {
                HStack(spacing: 7) {
                    if conversation.teamID != nil || conversation.teamName != nil {
                        Image(systemName: "person.3.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.accent)
                            .frame(width: 12)
                    } else {
                        Circle()
                            .fill(agentStore.snapshot.selectedConversationID == conversation.id ? CodexTheme.secondary : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    Text(conversation.title).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(CodexSidebarButtonStyle())
            Menu { conversationMenu(conversation) } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("对话 \(conversation.title) 的更多操作")
        }
        .codexSidebarRow(selected: agentStore.snapshot.selectedConversationID == conversation.id, depth: 19, compact: store.settings.density == .compact)
        .contextMenu { conversationMenu(conversation) }
    }

    private func statusColor(_ status: MissionStatus) -> Color {
        switch status {
        case .succeeded: CodexTheme.green
        case .running, .planning: CodexTheme.accent
        case .waiting: CodexTheme.orange
        case .failed: .red
        case .cancelled: CodexTheme.tertiary
        default: CodexTheme.tertiary
        }
    }

    @ViewBuilder
    private func workflowMenu(_ workflow: ResearchWorkflow) -> some View {
        Button("打开") { onSelectWorkflow(workflow.id) }
        Button("重命名") { onRenameWorkflow(workflow.id) }
        Button("转移到项目…") { onMoveWorkflow(workflow.id) }
        Button("复制") { onDuplicateWorkflow(workflow.id) }
        Divider()
        Button("删除", role: .destructive) { onDeleteWorkflow(workflow.id) }
    }

    @ViewBuilder
    private func conversationMenu(_ conversation: AgentConversation) -> some View {
        Button("打开") { onSelectConversation(conversation.id) }
        Button("重命名") { onRenameConversation(conversation.id) }
        Button("转移到项目…") { onMoveConversation(conversation.id) }
        Button("复制对话") { onDuplicateConversation(conversation.id) }
        Divider()
        Button("删除对话", role: .destructive) { onDeleteConversation(conversation.id) }
    }

    @ViewBuilder
    private func projectMenu(_ project: ResearchProject) -> some View {
        Button("管理项目与资料") {
            selectedProjectID = project.id
            showingResources = true
        }
        Button("新建研究任务…") { onNewTask(project.id) }
        Button("重命名项目") { onRenameProject(project.id) }
        Divider()
        Button("删除项目", role: .destructive) { onDeleteProject(project.id) }
    }
}

private struct CodexSidebarLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 9) {
            configuration.icon
                .frame(width: 16)
                .font(.system(size: 11.5, weight: .regular))
            configuration.title
        }
    }
}
