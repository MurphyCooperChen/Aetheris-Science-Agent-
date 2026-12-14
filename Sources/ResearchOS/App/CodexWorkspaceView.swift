import SwiftUI
import AppKit

enum CodexMainMode: String, CaseIterable, Identifiable {
    case chat = "对话"
    case canvas = "画布"
    case split = "并排"
    case runs = "运行记录"
    var id: String { rawValue }
}

struct CodexWorkspaceView: View {
    var onSwitchWorkspace: ((URL) -> Void)?

    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(AgentRunHistoryStore.self) private var runHistory
    @Environment(WorkflowStore.self) private var workflowStore
    @Environment(WorkspaceManager.self) private var workspaceManager
    @Environment(WindowManager.self) private var windows

    @State var selectedProjectID: UUID?
    @State var selectedPaperIDs: Set<UUID> = []
    @State var selectedDatasetIDs: Set<UUID> = []
    @State var prompt = ""
    /// Canvas references are drafts per conversation. Switching conversations
    /// must never leak a node report into another chat's preflight packet.
    @State var draftCanvasReferences: [UUID: [CanvasContextReference]] = [:]
    @State var pendingCanvasReferencesAfterNaming: [CanvasContextReference] = []
    @State var isRestoringConversationContext = false
    @State var contextRestoreToken = 0
    @State var canvasReferenceTarget: CanvasReferenceTargetRequest?
    @State var mainMode: CodexMainMode = .chat
    @State var isSidebarVisible = true
    @State var showingSettings = false
    @AppStorage("AetherisApprovalMode") private var approvalMode = "automatic"
    @AppStorage("AetherisComposerMode") private var composerMode = "chat"
    @State var showingResourcePicker = false
    @State var showingResources = false
    @State var showingSearch = false
    @State var showingTeams = false
    @State var showingWorkflowUnavailable = false
    @State var citationTarget: CitationTarget?
    @State var artifactPreview: MissionArtifactPreviewRequest?
    @State var runtime: AgentRuntime?
    @State var workflowExecution: WorkflowExecutionViewModel?
    @State var updateManager = AppUpdateManager()
    @State var cloudAccount = CloudSessionCoordinator.shared
    @State var missionStore: MissionStore?
    @State var paperStore: PaperStore?
    @State var selectedPaperID: UUID?
    @State var showingPaperWorkspace = false
    @State var missionRunner: MissionRunner?
    @State var selectedMissionID: UUID?
    @State var researchDeliverables = MissionDeliverableSelection()
    @State var missionPanelTab: MissionWorkspaceTab = .summary
    @State var missionPanelExpanded = false
    @State var missionSidePrompt = ""
    @State var latestMissionContextPacket: AgentContextPacket?
    @State var pendingSelectionAnchor: SelectionAnchor?
    @State var activeWorkflow: ResearchWorkflow?
    @State var didApplyLaunchMode = false
    @State var showingWorkflowTemplates = false
    @State var missionDraft: MissionDraftRequest?
    @State var workflowPendingDeletion: ResearchWorkflow?
    @State var nameRequest: ResourceNameRequest?
    @State var pendingPromptAfterNaming: String?
    @State var renameTarget: RenameTarget?
    @State var moveTarget: MoveTarget?
    @State var conversationPendingDeletion: AgentConversation?
    @State var projectPendingDeletion: ResearchProject?
    @State var settingsSection: AetherisSettingsSection = .general
    @State var pendingTemplate: WorkflowTemplateKind?
    @State var themeRefresh = 0
    @FocusState var composerFocused: Bool

    private var conversation: AgentConversation? {
        agentStore.selectedConversation
    }

    private var conversationDeletionPresented: Binding<Bool> {
        Binding(
            get: { conversationPendingDeletion != nil },
            set: { if !$0 { conversationPendingDeletion = nil } }
        )
    }

    private var projectDeletionPresented: Binding<Bool> {
        Binding(
            get: { projectPendingDeletion != nil },
            set: { if !$0 { projectPendingDeletion = nil } }
        )
    }


    private var modelSettingsPresented: Binding<Bool> {
        Binding(
            get: { showingSettings },
            set: { presented in
                if presented { settingsSection = .models }
                showingSettings = presented
            }
        )
    }

    private var selectedProject: ResearchProject? {
        store.projects.first { $0.id == selectedProjectID }
    }

    private var pendingCanvasReferences: [CanvasContextReference] {
        guard let conversationID = conversation?.id else {
            return pendingCanvasReferencesAfterNaming
        }
        return draftCanvasReferences[conversationID] ?? []
    }

    private var canvasReferencesBinding: Binding<[CanvasContextReference]> {
        Binding(
            get: { pendingCanvasReferences },
            set: { references in
                if let conversationID = conversation?.id {
                    draftCanvasReferences[conversationID] = references
                } else {
                    pendingCanvasReferencesAfterNaming = references
                }
            }
        )
    }

    private var pendingApprovals: [PendingApproval] {
        runtime?.runs.values.compactMap(\.pendingApproval) ?? []
    }

    private var workspacePresentation: some View {
        workspaceLayout
        .background(CodexTheme.background)
        .preferredColorScheme(store.settings.appearance.colorScheme)
        .tint(CodexTheme.accent)
        .environment(\.labCrewThemeRefresh, themeRefresh)
        .environment(\.labCrewFontSize, store.settings.fontSize)
        .environment(\.labCrewReduceMotion, store.settings.reducedMotion)
        .font(.system(size: store.settings.fontSize))
        .onAppear {
            CodexTheme.update(settings: store.settings)
            // The first body can be evaluated before the persisted workspace
            // settings are installed. Publish one invalidation so children that
            // only read static CodexTheme colors (for example the inspector)
            // discard the initial palette too.
            themeRefresh += 1
        }
        .onChange(of: store.settings) { _, settings in
            CodexTheme.update(settings: settings)
            themeRefresh += 1
            store.save()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))) { _ in
            guard store.settings.appearance == .system else { return }
            CodexTheme.update(settings: store.settings)
            themeRefresh += 1
        }
        .modifier(WorkspaceCoreSheetsModifier(
            cloudAccount: cloudAccount,
            showingSettings: $showingSettings,
            nameRequest: $nameRequest,
            canvasReferenceTarget: $canvasReferenceTarget,
            renameTarget: $renameTarget,
            moveTarget: $moveTarget,
            conversationPendingDeletion: $conversationPendingDeletion,
            projectPendingDeletion: $projectPendingDeletion,
            settingsSection: $settingsSection,
            selectedProjectID: selectedProjectID,
            pendingPromptAfterNaming: $pendingPromptAfterNaming,
            pendingCanvasReferencesAfterNaming: $pendingCanvasReferencesAfterNaming,
            pendingTemplate: $pendingTemplate,
            onSwitchWorkspace: { handleWorkspaceSwitch(to: $0) },
            commitNameRequest: commitNameRequest,
            attachCanvasReference: attachCanvasReference,
            commitRename: commitRename,
            commitMove: commitMove,
            deleteConversation: deleteConversation,
            deleteProject: deletePendingProject
        ))
        .modifier(WorkspaceResourceSheetsModifier(
            selectedPaperIDs: $selectedPaperIDs,
            selectedDatasetIDs: $selectedDatasetIDs,
            showingResourcePicker: $showingResourcePicker,
            showingResources: $showingResources,
            showingWorkflowTemplates: $showingWorkflowTemplates,
            workflowPendingDeletion: $workflowPendingDeletion,
            showingSearch: $showingSearch,
            showingTeams: $showingTeams,
            citationTarget: $citationTarget,
            artifactPreview: $artifactPreview,
            showingWorkflowUnavailable: $showingWorkflowUnavailable,
            settingsSection: $settingsSection,
            nameRequest: $nameRequest,
            pendingTemplate: $pendingTemplate,
            selectedProjectID: $selectedProjectID,
            deleteWorkflow: deleteWorkflow,
            selectConversation: selectConversation
        ))
    }

    var body: some View {
        workspacePresentation
        .onReceive(NotificationCenter.default.publisher(for: .researchOSShowModelSettings)) { _ in
            settingsSection = .models
            showingSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .labCrewShowSettings)) { notification in
            guard onSwitchWorkspace == nil || workspaceManager.rootURL == store.supportDirectory else { return }
            if let section = notification.object as? AetherisSettingsSection {
                settingsSection = section
            } else {
                settingsSection = .general
            }
            showingSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSShowMissionArtifacts)) { _ in
            missionPanelTab = .files
            missionPanelExpanded = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSPreviewMissionArtifact)) { notification in
            guard let artifact = notification.userInfo?["artifact"] as? MissionArtifact,
                  let root = notification.userInfo?["directory"] as? URL,
                  artifact.relativePath.hasPrefix("Artifacts/") else { return }
            guard let url = MissionArtifactLibrary.workspaceArtifactURL(
                relativePath: artifact.relativePath,
                workspaceRoot: root
            ), FileManager.default.fileExists(atPath: url.path) else { return }
            // Ordinary agent artifacts live under Artifacts/. Limit HTML
            // subresources and file access to that directory, not the whole
            // workspace containing internal stores and credentials metadata.
            let artifactsRoot = root.appendingPathComponent("Artifacts", isDirectory: true)
            artifactPreview = MissionArtifactPreviewRequest(url: url, root: artifactsRoot, title: artifact.name)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherisAskSelection)) { notification in
            let text = (notification.userInfo?["text"] as? String) ?? ""
            let messageID = notification.userInfo?["messageID"] as? UUID
            guard !text.isEmpty else { return }
            pendingSelectionAnchor = SelectionAnchor(
                selectedText: text,
                messageID: messageID,
                taskID: nil,
                runID: nil,
                locator: currentMission?.id.uuidString
            )
            beginNewTask(projectID: selectedProjectID)
            selectedMissionID = nil
            guard let conversation = agentStore.createConversation(
                projectID: selectedProjectID,
                title: "选中追问 · \(text.prefix(18))"
            ) else { return }
            var anchored = conversation
            anchored.selectionAnchor = pendingSelectionAnchor
            agentStore.update(anchored)
            selectConversation(id: conversation.id)
            prompt = "针对这段内容追问：\n\n> \(text.prefix(2_000))\n\n我的问题："
        }
        .onReceive(NotificationCenter.default.publisher(for: .labCrewNewTask)) { _ in
            beginNewTask()
        }
        .onReceive(NotificationCenter.default.publisher(for: .labCrewModelSettingsDidFinish)) { _ in
            guard let pending = pendingPromptAfterNaming else { return }
            prompt = pending
            pendingPromptAfterNaming = nil
            if conversation != nil { send() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSNewConversation)) { _ in
            requestNewConversation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSQuickOpen)) { _ in
            showingResources = true
        }
        .onAppear(perform: initialize)
        .onChange(of: approvalMode) { _, newValue in
            runtime?.approvalMode = newValue
            missionRunner?.approvalMode = newValue
        }
        .onChange(of: workflowStore.snapshot.workflows) { _, workflows in
            guard let id = activeWorkflow?.id,
                  let stored = workflows.first(where: { $0.id == id }),
                  stored != activeWorkflow else { return }
            activeWorkflow = stored
        }
        .onChange(of: conversation?.id) { _, newID in
            syncContextFromConversation()
            selectedMissionID = MissionWorkspaceSelection.missionID(
                forConversationID: newID,
                in: missionStore?.missions ?? []
            )
            if selectedMissionID != nil {
                missionPanelExpanded = true
                if let mission = currentMission,
                   MissionWorkspaceSelection.isSideConversation(newID, of: mission) {
                    missionPanelTab = .sideChat
                }
            } else {
                missionPanelExpanded = false
            }
        }
        .onChange(of: missionStore?.missions) { _, missions in
            syncPaperMissionArtifacts(missions)
            guard selectedMissionID != nil,
                  let mission = currentMission,
                  let conversationID = mission.conversationID,
                  agentStore.snapshot.selectedConversationID != conversationID,
                  agentStore.snapshot.selectedConversationID != mission.sideConversationID,
                  let selected = agentStore.snapshot.conversations.first(where: { $0.id == conversationID }) else { return }
            agentStore.snapshot.selectedConversationID = selected.id
            agentStore.save()
        }
        .onChange(of: selectedProjectID) { oldValue, newValue in
            // Programmatic restoration from a conversation must not turn
            // "this chat has two selected papers" into "all project papers".
            guard !isRestoringConversationContext, oldValue != newValue, let newValue else { return }
            selectedPaperIDs = Set(store.papers.filter { $0.projectID == newValue }.map(\.id))
            selectedDatasetIDs = Set(store.datasets.filter { $0.projectID == newValue }.map(\.id))
        }
        .sheet(item: $missionDraft) { draft in
            missionComposerSheet(draft)
        }
    }

    /// 长任务不再由一句话直接启动：先让用户确认问题、授权与预算，再创建并运行。
    private func missionComposerSheet(_ draft: MissionDraftRequest) -> some View {
        let authorization = MissionStartDefaults.authorization(approvalMode: approvalMode)
        return MissionComposerView(
            store: missionStore,
            projectID: selectedProjectID,
            initialQuestion: draft.question,
            initialAuthorization: authorization,
            showsTemplatePicker: draft.paperNodeID == nil,
            onCancel: {
                missionDraft = nil
                if draft.paperNodeID == nil,
                   prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    prompt = draft.question
                }
            },
            onCreate: { question, auth, budget, template in
                guard let profile = resolveRunProfile(promptOnMissing: true) else {
                    missionDraft = nil
                    if draft.paperNodeID == nil { prompt = question }
                    return
                }
                missionDraft = nil
                if let nodeID = draft.paperNodeID {
                    launchPaperMission(
                        nodeID: nodeID,
                        question: question,
                        authorization: auth,
                        budget: budget,
                        profileID: profile.id
                    )
                } else {
                    createMission(
                        question: question,
                        authorization: auth,
                        budget: budget,
                        template: template,
                        deliverables: researchDeliverables,
                        preferredProfileID: profile.id,
                        reuseConversationID: draft.conversationID
                    )
                }
            }
        )
    }

    private func deletePendingProject() {
        guard let item = projectPendingDeletion else { return }
        do {
            try WorkspaceProjectActions.deleteProject(
                id: item.id,
                store: store,
                agentStore: agentStore,
                workflowStore: workflowStore
            )
            if selectedProjectID == item.id { selectedProjectID = nil }
            projectPendingDeletion = nil
        } catch {
            store.report(error)
        }
    }

    private var workspaceLayout: some View {
        HStack(spacing: 0) {
            sidebarColumn
            centerColumn
        }
    }

    private var centerColumn: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                CodexTopBar(
                projects: store.projects,
                selectedProjectID: $selectedProjectID,
                isSidebarVisible: $isSidebarVisible,
                reducedMotion: store.settings.reducedMotion,
                projectName: selectedProject?.name ?? "选择项目",
                conversationTitle: conversation?.title ?? "新对话",
                mainMode: $mainMode,
                isMissionWorkspaceVisible: missionPanelExpanded,
                hasMissionWorkspace: currentMission != nil,
                onToggleMissionWorkspace: toggleMissionWorkspace,
                showingResources: $showingResources,
                showingModelSettings: $showingSettings,
                conversationID: conversation?.id,
                onDuplicateConversation: duplicateConversation,
                onRenameConversation: beginRenameConversation
            )
            Divider().overlay(CodexTheme.border)
            if updateManager.silentUpdateAvailable, case .available(let manifest) = updateManager.state {
                UpdateAvailableBanner(
                    manifest: manifest,
                    onDownload: { Task { await updateManager.downloadAndVerify(manifest) } },
                    onLater: { updateManager.silentUpdateAvailable = false },
                    onSkip: { updateManager.skip(manifest) },
                    onOpenSettings: {
                        settingsSection = .about
                        showingSettings = true
                    }
                )
            }
            if case .downloading(let progress) = updateManager.state, updateManager.silentUpdateAvailable {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(CodexTheme.accent)
            }
            if updateManager.silentUpdateAvailable {
                if case .ready(let archive, let manifest) = updateManager.state {
                    UpdateReadyBanner(
                        version: manifest.version,
                        onInstall: {
                            do { try updateManager.installAndRestart(archiveURL: archive) }
                            catch { updateManager.state = .failed(error.localizedDescription) }
                        },
                        onDismiss: { updateManager.silentUpdateAvailable = false }
                    )
                } else if case .failed(let message) = updateManager.state {
                    UpdateFailureBanner(message: message) {
                        updateManager.silentUpdateAvailable = false
                    }
                }
            }
            centerContent
            }
            .background(CodexTheme.background)
            .padding(.trailing, currentMission == nil ? 0 : (missionPanelExpanded ? 414 : 58))

            HStack(alignment: .top, spacing: 0) {
                if missionPanelExpanded, let mission = currentMission {
                    MissionWorkspacePanel(
                        mission: mission,
                        directory: currentMissionDirectory,
                        runtime: runtime,
                        runner: missionRunner,
                        store: missionStore,
                        tab: $missionPanelTab,
                        sidePrompt: $missionSidePrompt,
                        showingModelSettings: $showingSettings,
                        onSendSideChat: sendMissionSideChat,
                        onOpenTerminal: openMissionTerminal,
                        contextPacket: missionRunner?.latestNodeContextPacket ?? latestMissionContextPacket,
                        onOpenGraph: { openMissionGraph(mission) },
                        onStop: { missionRunner?.stop() },
                        onRetry: { missionRunner?.retryFailed(missionID: mission.id) }
                    )
                    .frame(width: 360)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if currentMission != nil {
                    MissionWorkspaceRail(selection: $missionPanelTab, isExpanded: $missionPanelExpanded)
                }
            }
            .padding(.top, 4)
        }
        .background(CodexTheme.background)
    }

    @ViewBuilder
    private var sidebarColumn: some View {
        if isSidebarVisible {
            CodexSidebar(
                cloudAccount: cloudAccount,
                papers: paperStore?.papers ?? [],
                selectedPaperID: selectedPaperID,
                onSelectPaper: openPaper,
                onNewPaper: createPaperFromSidebar,
                selectedProjectID: $selectedProjectID,
                mainMode: $mainMode,
                showingResources: $showingResources,
                showingSearch: $showingSearch,
                showingWorkflowUnavailable: $showingWorkflowUnavailable,
                showingWorkflowTemplates: $showingWorkflowTemplates,
                workflows: workflowStore.snapshot.workflows,
                selectedWorkflowID: activeWorkflow?.id,
                missions: missionStore?.missions ?? [],
                selectedMissionID: selectedMissionID,
                onSelectMission: { id in
                    selectedMissionID = id
                    if let mission = missionStore?.mission(id: id) {
                        ensureMissionConversation(mission)
                    }
                    mainMode = .chat
                    missionPanelExpanded = false
                },
                pendingApprovals: pendingApprovals,
                onOpenApproval: { conversationID in
                    selectConversation(id: conversationID)
                    mainMode = .chat
                },
                onOpenGeneralSettings: {
                    settingsSection = .general
                    showingSettings = true
                },
                onNewConversation: requestNewConversation,
                onSelectConversation: selectConversation,
                onRenameConversation: beginRenameConversation,
                onMoveConversation: beginMoveConversation,
                onDeleteConversation: { id in
                    conversationPendingDeletion = agentStore.snapshot.conversations.first { $0.id == id }
                },
                onDuplicateConversation: duplicateConversation,
                onNewWorkflow: requestNewWorkflow,
                onSelectWorkflow: selectWorkflow,
                onRenameWorkflow: beginRenameWorkflow,
                onMoveWorkflow: beginMoveWorkflow,
                onDeleteWorkflow: { id in
                    workflowPendingDeletion = workflowStore.snapshot.workflows.first { $0.id == id }
                },
                onDuplicateWorkflow: duplicateWorkflow,
                onNewTask: { beginNewTask(projectID: $0) },
                onRenameProject: beginRenameProject,
                onDeleteProject: { id in
                    projectPendingDeletion = store.projects.first { $0.id == id }
                }
            )
            .frame(width: CodexTheme.sidebarWidth)
            .transition(store.settings.reducedMotion ? .identity : .move(edge: .leading).combined(with: .opacity))
        }
    }

    private func beginMoveConversation(id: UUID) {
        guard let item = agentStore.snapshot.conversations.first(where: { $0.id == id }) else { return }
        moveTarget = MoveTarget(kind: .conversation, id: id, name: item.title, projectID: item.projectID)
    }

    private func beginMoveWorkflow(id: UUID) {
        guard let item = workflowStore.snapshot.workflows.first(where: { $0.id == id }) else { return }
        moveTarget = MoveTarget(kind: .workflow, id: id, name: item.name, projectID: item.projectID)
    }

    private func beginNewTask(projectID: UUID?) {
        selectedMissionID = nil
        showingPaperWorkspace = false
        mainMode = .chat
        // 新任务直接落在主输入框，不再经过二级配置工作台。
        if let current = conversation, current.messages.isEmpty, current.selectionAnchor == nil {
            prompt = ""
        } else {
            _ = createConversation(named: "新的研究任务", projectID: projectID)
        }
        missionPanelExpanded = false
        missionSidePrompt = ""
    }

    private func beginRenameProject(id: UUID) {
        guard let project = store.projects.first(where: { $0.id == id }) else { return }
        renameTarget = RenameTarget(kind: .project, id: id, name: project.name)
    }

    private var settingsSheetContent: some View {
        AetherisSettingsView(
            section: settingsSection,
            selectedProjectID: selectedProjectID,
            updateManager: updateManager,
            cloudAccount: cloudAccount
        )
    }

    @ViewBuilder
    private var centerContent: some View {
        if showingPaperWorkspace, let paperStore, let currentPaperID = selectedPaperID {
            PaperWorkspaceView(
                store: paperStore,
                paperID: Binding(
                    get: { selectedPaperID ?? currentPaperID },
                    set: { newID in
                        selectedPaperID = newID
                        paperStore.select(id: newID)
                    }
                ),
                onOpenMission: { newID in openPaper(newID) },
                onOpenCanvas: {
                    if let missionID = paperStore.paper(id: selectedPaperID)?.activeMissionID {
                        selectedMissionID = missionID
                        if let mission = missionStore?.mission(id: missionID) {
                            openMissionGraph(mission)
                        }
                    }
                },
                onStartMission: { nodeID in
                    presentPaperMission(nodeID: nodeID)
                }
            )
        } else {
        switch mainMode {
        case .chat:
            CodexConversationColumn(
                conversation: conversation,
                runtime: runtime,
                mission: currentMission,
                missionDirectory: currentMissionDirectory,
                onPreviewArtifact: { artifact, directory in
                    let missionURL = MissionArtifactLibrary.secureURL(
                        relativePath: artifact.relativePath,
                        directory: directory
                    )
                    let workspaceURL = MissionArtifactLibrary.workspaceArtifactURL(
                        relativePath: artifact.relativePath,
                        workspaceRoot: directory
                    )
                    guard let url = missionURL ?? workspaceURL,
                          FileManager.default.fileExists(atPath: url.path) else {
                        missionPanelTab = .files
                        missionPanelExpanded = true
                        NotificationCenter.default.post(name: .researchOSShowMissionArtifacts, object: nil)
                        return
                    }
                    if store.settings.artifactOpenLocation == .newWindow {
                        NSWorkspace.shared.open(url)
                        return
                    }
                    // Use the direct callback for conversation cards. A global
                    // notification may be consumed by another restored scene.
                    let isWorkspaceArtifact = artifact.relativePath.hasPrefix("Artifacts/")
                    let root = isWorkspaceArtifact
                        ? directory.appendingPathComponent("Artifacts", isDirectory: true)
                        : directory
                    artifactPreview = MissionArtifactPreviewRequest(
                        url: url,
                        root: root,
                        title: artifact.name
                    )
                },
                prompt: $prompt,
                selectedProject: selectedProject,
                selectedPaperCount: selectedPaperIDs.count,
                selectedDatasetCount: selectedDatasetIDs.count,
                selectedPaperIDs: Array(selectedPaperIDs),
                selectedDatasetIDs: Array(selectedDatasetIDs),
                canvasReferences: canvasReferencesBinding,
                showingResourcePicker: $showingResourcePicker,
                showingModelSettings: $showingSettings,
                approvalMode: $approvalMode,
                composerMode: $composerMode,
                deliverables: $researchDeliverables,
                workspaceName: (workspaceManager.rootURL ?? store.supportDirectory).lastPathComponent,
                onChooseWorkspace: chooseWorkspaceFolder,
                onSend: send,
                onNewConversation: requestNewConversation,
                onSendToCanvas: sendChatTextToCanvas,
                onForkMessage: forkAndRegenerate
            )
        case .canvas:
            if let currentWorkflow = activeWorkflow {
                WorkflowCanvasView(
                    workflow: currentWorkflow,
                    store: workflowStore,
                    execution: workflowExecution,
                    onWorkflowChange: { updated in
                        activeWorkflow = updated
                    },
                    onRun: runActiveWorkflow,
                    onRetry: { workflowExecution?.retryFailedNodes(workflow: activeWorkflow, runtime: runtime) },
                    onReferenceToChat: referenceCanvasToChat
                )
                .id(currentWorkflow.id)
            } else {
                CodexWorkflowPlaceholder(mode: mainMode) { mainMode = .chat }
            }
        case .split:
            CodexSplitWorkflowView(
                conversation: conversation,
                runtime: runtime,
                execution: workflowExecution,
                workflow: activeWorkflow,
                prompt: $prompt,
                onSend: send,
                onBackToChat: { mainMode = .chat }
            )
        case .runs:
            WorkflowRunHistoryView(store: workflowStore, execution: workflowExecution, onReplay: { runID in
                try workflowExecution?.replay(from: runID, runtime: runtime)
                if let summary = workflowStore.snapshot.runSummaries.first(where: { $0.id == runID }) {
                    mainMode = .canvas
                    if let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == summary.workflowID }) {
                        activeWorkflow = workflow
                    }
                }
            })
        }
        }
    }

    // MARK: Mission 工作区

    private func toggleMissionWorkspace() {
        guard currentMission != nil else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            missionPanelExpanded.toggle()
        }
    }

    private var currentMission: ResearchMission? {
        missionStore?.mission(id: selectedMissionID)
    }

    private func ensureMissionConversation(_ mission: ResearchMission) {
        if let conversationID = mission.conversationID,
           agentStore.snapshot.conversations.contains(where: { $0.id == conversationID }) {
            agentStore.snapshot.selectedConversationID = conversationID
            selectedProjectID = mission.projectID ?? selectedProjectID
            return
        }
        guard var current = missionStore?.mission(id: mission.id) else { return }
        let conversation = agentStore.createConversation(
            projectID: current.projectID ?? selectedProjectID,
            title: String(current.question.prefix(28))
        )
        guard let conversation else { return }
        var starter = conversation
        starter.messages.append(AgentMessage(role: .user, content: current.question))
        starter.messages.append(AgentMessage(
            role: .assistant,
            content: "已恢复这个研究任务的对话。你可以继续追问研究进展、证据或产物；右侧可查看阶段、执行动态和文件。"
        ))
        agentStore.update(starter)
        current.conversationID = conversation.id
        missionStore?.upsert(current)
        selectedProjectID = current.projectID ?? selectedProjectID
    }

    private var paperContextForCurrentConversation: String? {
        guard let paperID = selectedPaperID,
              let paper = paperStore?.paper(id: paperID),
              paper.activeMissionID == selectedMissionID || showingPaperWorkspace else { return nil }
        return PaperMemory.contextBlock(for: paper)
    }

    private var missionContextForCurrentConversation: String? {
        if let paperContextForCurrentConversation { return paperContextForCurrentConversation }
        guard composerMode == "research",
              let mission = currentMission, mission.conversationID == conversation?.id else { return nil }
        var lines = [
            "研究目标：\(mission.question)",
            "总状态：\(mission.status.displayName)",
            "阶段：" + mission.tasks.map { "\($0.title)[\($0.status.displayName)]" }.joined(separator: " → ")
        ]
        if let pause = mission.pauseMessage, !pause.isEmpty { lines.append("暂停/错误：\(pause)") }
        let recent = mission.events.suffix(8).map { "\($0.title)：\($0.detail)" }
        if !recent.isEmpty { lines.append("最近动态：\n" + recent.joined(separator: "\n")) }
        let files = mission.artifacts.suffix(20).map(\.relativePath)
        if !files.isEmpty { lines.append("已登记产物：\(files.joined(separator: ", "))") }
        if let directory = currentMissionDirectory {
            let memory = directory.appendingPathComponent(MissionMemory.fileName)
            if let text = try? String(contentsOf: memory, encoding: .utf8) {
                lines.append("项目接力记忆 \(MissionMemory.fileName)（节选）：\n\(text.prefix(6_000))")
            } else {
                lines.append(MissionMemory.evidenceSummary(directory: directory))
            }
        }
        lines.append("你正在与用户进行持续主对话。不要重复推送任务卡片；可以解释进展、回答证据与产物问题，或提出下一步。涉及新的外部检索、代码或写入时仍遵守审批。")
        return lines.joined(separator: "\n")
    }

    private var currentMissionDirectory: URL? {
        guard let mission = currentMission else { return nil }
        return try? missionStore?.directory(for: mission)
    }

    private func createMission(
        question: String,
        authorization: MissionAuthorization,
        budget: MissionBudget,
        template: MissionTemplate?,
        deliverables: MissionDeliverableSelection = .init(),
        preferredProfileID: UUID? = nil,
        reuseConversationID: UUID? = nil
    ) {
        guard let missionStore else { return }
        var mission = ResearchMission(question: question, projectID: selectedProjectID)
        mission.authorization = authorization
        mission.deliverables = deliverables
        mission.budget = budget
        mission.status = .planning
        mission.workspaceDirectory = "Missions/\(mission.id.uuidString)"
        if let template {
            mission.tasks = template.tasks(question: question)
            mission.status = .ready
        }

        let missionConversation: AgentConversation
        if let reuseConversationID,
           let existing = agentStore.snapshot.conversations.first(where: { $0.id == reuseConversationID }) {
            missionConversation = existing
        } else {
            guard let created = agentStore.createConversation(
                projectID: selectedProjectID,
                title: String(question.prefix(28))
            ) else { return }
            missionConversation = created
        }
        mission.conversationID = missionConversation.id
        var starter = missionConversation
        if ["新对话", "新的研究任务", "新的研究对话"].contains(starter.title) {
            starter.title = String(question.prefix(28))
        }
        if starter.projectID == nil, let selectedProjectID {
            starter.projectID = selectedProjectID
        }
        let alreadyContainsQuestion = starter.messages.contains { message in
            message.role == .user && message.content.trimmingCharacters(in: .whitespacesAndNewlines) == question
        }
        if !alreadyContainsQuestion {
            starter.messages.append(AgentMessage(role: .user, content: question))
        }
        starter.messages.append(AgentMessage(
            role: .assistant,
            content: "已创建研究任务。我会先规划检索与证据综合，再按你选择的格式生成交付物。你可以继续在这里追问；阶段、执行动态和产物在右侧任务面板，完整依赖图可在画布查看。"
        ))
        agentStore.update(starter)
        agentStore.snapshot.selectedConversationID = missionConversation.id
        agentStore.save()

        missionStore.upsert(mission)
        _ = try? missionStore.directory(for: mission)
        if let preferredProfileID { agentStore.selectProfile(preferredProfileID) }
        selectedMissionID = mission.id
        prompt = ""
        mainMode = .chat
        missionPanelExpanded = true
        missionPanelTab = .summary
        // “开始自动研究”是一次完整目标流程：规划成功后立即执行，不能停在待运行。
        missionRunner?.run(missionID: mission.id)
    }

    private func sendMissionSideChat() {
        let text = missionSidePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, var mission = currentMission, let runtime else { return }
        if let existing = mission.sideConversationID,
           agentStore.snapshot.conversations.contains(where: { $0.id == existing }),
           runtime.state(for: existing)?.isRunning == true {
            return
        }
        let conversation: AgentConversation
        if let id = mission.sideConversationID,
           let existing = agentStore.snapshot.conversations.first(where: { $0.id == id }) {
            conversation = existing
        } else {
            guard let created = agentStore.createConversation(
                projectID: mission.projectID,
                title: "侧边追问 · \(mission.question.prefix(24))"
            ) else { return }
            conversation = created
            mission.sideConversationID = created.id
            missionStore?.upsert(mission)
        }
        guard let profile = agentStore.selectedProfile else { return }
        // 每次追问都重新带入最新任务状态和已有产物清单；侧边会话独立于主 DAG。
        let artifactList = mission.artifacts.suffix(20).map(\.relativePath).joined(separator: ", ")
        let taskList = mission.tasks.map { "\($0.title)(\($0.status.displayName))" }.joined(separator: "；")
        let anchored = """
        【当前研究任务摘要】
        问题：\(mission.question)
        状态：\(mission.status.displayName)
        任务：\(taskList)
        已有产物：\(artifactList.isEmpty ? "暂无" : artifactList)
        工作区文件可通过研究工具读取；回答涉及事实时区分已核验证据与推断，不要编造文献。

        【我的追问】
        \(text)
        """
        var context = AgentContext(projectID: mission.projectID, paperIDs: mission.paperIDs, datasetIDs: mission.datasetIDs)
        if let directory = currentMissionDirectory {
            let refs = mission.artifacts.suffix(6).compactMap { artifact -> CanvasContextReference? in
                let url = directory.appendingPathComponent(artifact.relativePath)
                guard let data = try? Data(contentsOf: url),
                      let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
                return CanvasContextReference(
                    title: "任务产物 · \(artifact.name)",
                    content: String(text.prefix(12_000)),
                    source: AgentContextSource(projectID: mission.projectID)
                )
            }
            context.canvasReferences = refs
        }
        runtime.send(prompt: anchored, conversation: conversation, context: context, profile: profile)
        missionSidePrompt = ""
    }

    /// 论文节点执行同样先进入任务确认页：代码执行、写入笔记等授权不再硬编码开启。
    private func presentPaperMission(nodeID: String) {
        guard let paperID = selectedPaperID,
              let paper = paperStore?.paper(id: paperID),
              let definition = PaperNodeCatalog.definition(nodeID) else { return }
        missionDraft = MissionDraftRequest(
            question: paperMissionQuestion(paper: paper, definition: definition),
            conversationID: conversation?.id,
            paperNodeID: nodeID
        )
    }

    private func paperMissionQuestion(paper: ResearchPaper, definition: PaperNodeDefinition) -> String {
        """
        论文项目：\(paper.title)
        当前阶段：\(definition.stage.title)
        本次只聚焦 \(definition.id) \(definition.title)。
        节点输入：\(definition.inputSummary)
        目标产物：\(definition.outputSummary)
        出口检查：\(definition.exitChecks.joined(separator: "；"))
        研究假说：\(paper.hypotheses.first?.statement ?? "待用户确认")
        已有缺口：\(paper.gaps.map(\.statement).joined(separator: "；"))
        请生成该节点的候选产物并保留来源；不得替作者做最终科学判断、作者确认或外部投稿。
        """
    }

    private func launchPaperMission(
        nodeID: String,
        question: String,
        authorization: MissionAuthorization,
        budget: MissionBudget,
        profileID: UUID
    ) {
        guard let paperID = selectedPaperID,
              var paper = paperStore?.paper(id: paperID),
              let definition = PaperNodeCatalog.definition(nodeID) else { return }
        createMission(
            question: question,
            authorization: authorization,
            budget: budget,
            template: nil,
            deliverables: MissionDeliverableSelection(items: [.report]),
            preferredProfileID: profileID
        )
        guard let missionID = selectedMissionID else { return }
        paper.missionIDs.append(missionID)
        paper.activeMissionID = missionID
        if let stageIndex = paper.stageRecords.firstIndex(where: { $0.stage == definition.stage }),
           var progress = paper.stageRecords[stageIndex].nodeProgress[nodeID] {
            progress.status = .running
            progress.updatedAt = Date()
            paper.stageRecords[stageIndex].nodeProgress[nodeID] = progress
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "node_mission_started",
            title: "\(nodeID) 已启动 Agent 执行",
            detail: definition.title,
            nodeID: nodeID
        ))
        paperStore?.upsert(paper)
        showingPaperWorkspace = false
        selectedMissionID = missionID
        missionPanelExpanded = true
    }

    private func syncPaperMissionArtifacts(_ missions: [ResearchMission]?) {
        guard let paperStore,
              let paperID = selectedPaperID,
              var paper = paperStore.paper(id: paperID),
              let missionID = paper.activeMissionID,
              let mission = missions?.first(where: { $0.id == missionID }) else { return }
        let imported = PaperMissionBridge.sync(mission: mission, into: &paper)
        if imported > 0 { paperStore.upsert(paper) }
    }

    private func openPaper(_ id: UUID) {
        selectedPaperID = id
        paperStore?.select(id: id)
        showingPaperWorkspace = true
        mainMode = .chat
        selectedMissionID = nil
        missionPanelExpanded = false
    }

    private func createPaperFromSidebar() {
        let alert = NSAlert()
        alert.messageText = "新建 SCI 论文项目"
        alert.informativeText = "输入工作标题；创建后显示完整七阶段与 29 节点清单。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "例如：钙钛矿稳定性的机制与可复现研究"
        field.setAccessibilityLabel("论文工作标题")
        field.setAccessibilityIdentifier("paper.alert.title")
        alert.accessoryView = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let paper = paperStore?.create(title: field.stringValue, researchType: .experiment) else { return }
        openPaper(paper.id)
    }

    private func openMissionGraph(_ mission: ResearchMission) {
        guard let id = mission.workflowID,
              let stored = workflowStore.snapshot.workflows.first(where: { $0.id == id }) else { return }
        let workflow = MissionGraphBuilder.repairedWorkflow(stored, mission: mission)
        if workflow != stored {
            activeWorkflow = workflowStore.upsert(workflow)
        } else {
            activeWorkflow = workflow
        }
        mainMode = .canvas
    }

    private func openMissionTerminal() {
        guard let directory = currentMissionDirectory else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", directory.path]
        try? process.run()
    }

    private func initialize() {
        Task { await cloudAccount.restore() }
        agentStore.syncCloudModels(CloudModelDescriptor.builtIn)
        let trialProfile = agentStore.ensureCloudTrialProfile()
        if agentStore.selectedProfile == nil {
            agentStore.selectProfile(trialProfile.id)
        }
        Task {
            if let models = try? await cloudAccount.fetchModelCatalog(), !models.isEmpty {
                agentStore.syncCloudModels(models)
            }
        }
        if missionStore == nil {
            let missions = MissionStore(storageDirectory: store.supportDirectory)
            missionStore = missions
            missionRunner = MissionRunner(store: missions, workspace: store, agentStore: agentStore, workflowStore: workflowStore)
            missionRunner?.approvalMode = approvalMode
        }
        if paperStore == nil {
            let papers = PaperStore(storageDirectory: store.supportDirectory)
            papers.writeGate = store.writeGate
            #if DEBUG
            if ProcessInfo.processInfo.environment["RESEARCHOS_UI_FIXTURE"] == "paper",
               papers.papers.isEmpty {
                _ = papers.create(title: "UI 走查 · 钙钛矿稳定性", researchType: .experiment, field: "材料")
            }
            #endif
            paperStore = papers
            selectedPaperID = papers.selectedPaperID
            #if DEBUG
            if ProcessInfo.processInfo.environment["RESEARCHOS_UI_OPEN_PAPER"] == "1",
               let selectedPaperID {
                showingPaperWorkspace = true
                mainMode = .chat
            }
            #endif
        }
        if runtime == nil {
            runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: runHistory)
            runHistory.markInterruptedRuns()
            Task { await updateManager.checkAutomaticallyIfNeeded() }
        }
        runtime?.approvalMode = approvalMode
        if workflowExecution == nil {
            workflowStore.markInterruptedRuns()
            workflowExecution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: store, agentStore: agentStore)
        }
        if selectedProjectID == nil {
            selectedProjectID = conversation?.projectID ?? store.projects.first?.id
        }
        if activeWorkflow == nil {
            if let selected = workflowStore.selectedWorkflow {
                activeWorkflow = selected
            }
        }
        if selectedMissionID == nil,
           let missionID = MissionWorkspaceSelection.missionID(
            forConversationID: agentStore.snapshot.selectedConversationID,
            in: missionStore?.missions ?? []
           ) {
            selectedMissionID = missionID
            missionPanelExpanded = true
            if let mission = currentMission,
               MissionWorkspaceSelection.isSideConversation(agentStore.snapshot.selectedConversationID, of: mission) {
                missionPanelTab = .sideChat
            }
        }
        syncContextFromConversation()
        if agentStore.selectedProfile == nil,
           !UserDefaults.standard.bool(forKey: "LabCrewDidDismissModelPrompt") {
            settingsSection = .models
            showingSettings = true
        }
        if !didApplyLaunchMode {
            didApplyLaunchMode = true
            if let mode = ProcessInfo.processInfo.environment["RESEARCHOS_UI_MODE"] {
                switch mode {
                case "canvas": mainMode = .canvas
                case "split": mainMode = .split
                case "runs": mainMode = .runs
                default: mainMode = .chat
                }
            }
        }
    }

    private func syncContextFromConversation() {
        guard let conversation else { return }
        isRestoringConversationContext = true
        contextRestoreToken += 1
        let token = contextRestoreToken
        selectedProjectID = conversation.projectID ?? selectedProjectID
        selectedPaperIDs = Set(conversation.paperIDs)
        selectedDatasetIDs = Set(conversation.datasetIDs)
        DispatchQueue.main.async {
            guard token == contextRestoreToken else { return }
            isRestoringConversationContext = false
        }
    }

    private func requestNewConversation() {
        beginNewTask(projectID: selectedProjectID)
    }

    /// Puts a chat report on the canvas as a pre-filled text_input node so it
    /// can feed downstream analysis nodes (closes the chat→canvas gap).
    private func sendChatTextToCanvas(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard var workflow = activeWorkflow,
              let definition = WorkflowNodeRegistry.shared.definition(for: "text_input") else { return }
        var node = definition.makeNode(x: 72, y: 72)
        var attempts = 0
        while workflow.nodes.contains(where: { other in
            let otherHeight = other.isCollapsed ? 34.0 : 150.0
            return node.x < other.x + other.width + 16
                && node.x + node.width + 16 > other.x
                && node.y < other.y + otherHeight + 16
                && node.y + 150.0 + 16 > other.y
        }), attempts < 400 {
            node.x += 28
            node.y += 28
            attempts += 1
        }
        node.parameters["text"] = .string(text)
        workflow.nodes.append(node)
        activeWorkflow = workflow
        workflowStore.upsert(workflow)
        mainMode = .canvas
    }

    private func requestNewWorkflow() {
        guard !isWorkflowBusy else { return }
        nameRequest = ResourceNameRequest(
            kind: .workflow,
            projectID: selectedProjectID,
            field: store.settings.researchField,
            onCommit: { _, _, _ in }
        )
    }

    private func beginNewTask() {
        beginNewTask(projectID: selectedProjectID ?? store.projects.first?.id)
    }

    private func commitNameRequest(_ request: ResourceNameRequest) {
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let field = request.field.isEmpty ? "交叉学科" : request.field
        store.settings.researchField = field

        switch request.kind {
        case .task:
            let projectID: UUID
            if let requested = request.projectID, store.projects.contains(where: { $0.id == requested }) {
                projectID = requested
            } else if let selectedProjectID, store.projects.contains(where: { $0.id == selectedProjectID }) {
                projectID = selectedProjectID
            } else {
                projectID = store.addProject(
                    name: name,
                    field: field,
                    summary: "由研究任务创建，可在项目设置中补充研究问题与概述。"
                )
            }
            store.addTask(title: name, to: projectID)
            store.setResearchField(field, forProjectID: projectID)
            selectedProjectID = projectID
            agentStore.record("research_task_created", detail: name)
        case .conversation:
            guard let created = createConversation(named: name, projectID: request.projectID) else { return }
            let references = pendingCanvasReferencesAfterNaming
            pendingCanvasReferencesAfterNaming = []
            if !references.isEmpty {
                draftCanvasReferences[created.id] = references
            }
            if let pendingPromptAfterNaming {
                self.pendingPromptAfterNaming = nil
                prompt = pendingPromptAfterNaming
                send()
            }
        case .workflow:
            guard !isWorkflowBusy else { return }
            let projectID = request.projectID
            var workflow: ResearchWorkflow
            if let template = pendingTemplate, let projectID {
                switch template {
                case .literature:
                    workflow = WorkflowTemplates.literatureReview(projectID: projectID, store: workflowStore)
                case .data:
                    workflow = WorkflowTemplates.dataQuality(projectID: projectID, store: workflowStore)
                }
                workflow.name = name
                workflow = workflowStore.upsert(workflow)
            } else {
                guard let created = workflowStore.createWorkflow(name: name, projectID: projectID) else { return }
                workflow = created
            }
            pendingTemplate = nil
            if let projectID {
                store.setResearchField(field, forProjectID: projectID)
                selectedProjectID = projectID
            }
            activeWorkflow = workflow
            mainMode = .canvas
        }
    }

    private func commitRename(_ target: RenameTarget, name: String) {
        switch target.kind {
        case .project:
            store.renameProject(id: target.id, name: name)
        case .conversation:
            agentStore.renameConversation(id: target.id, title: name)
        case .workflow:
            workflowStore.renameWorkflow(id: target.id, name: name)
            if activeWorkflow?.id == target.id {
                activeWorkflow = workflowStore.snapshot.workflows.first { $0.id == target.id }
            }
        }
    }

    private func commitMove(_ target: MoveTarget, projectID: UUID?) {
        switch target.kind {
        case .conversation:
            agentStore.moveConversation(id: target.id, projectID: projectID)
            if conversation?.id == target.id { selectedProjectID = projectID }
        case .workflow:
            workflowStore.moveWorkflow(id: target.id, projectID: projectID)
            if activeWorkflow?.id == target.id {
                activeWorkflow = workflowStore.snapshot.workflows.first { $0.id == target.id }
                selectedProjectID = projectID
            }
        case .project:
            break
        }
    }

    private func handleWorkspaceSwitch(to url: URL) {
        prepareForWorkspaceSwitch()
        onSwitchWorkspace?(url)
    }

    private func chooseWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择研究工作区文件夹"
        panel.message = "在该文件夹中保存对话、Missions、证据与产物；可新建文件夹。"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = workspaceManager.rootURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        handleWorkspaceSwitch(to: url)
    }

    private func prepareForWorkspaceSwitch() {
        // Save while the old session gate is still active. Cancellation is
        // cooperative, so WorkspaceSession suspends writes only after opening
        // the new workspace; late callbacks are blocked by the runtime gates.
        store.save()
        agentStore.save()
        workflowStore.save()
        runtime?.cancelAll()
        workflowExecution?.interruptForWorkspaceSwitch()
    }

    @discardableResult
    private func createConversation(named name: String, projectID: UUID?) -> AgentConversation? {
        guard let conversation = agentStore.createConversation(projectID: projectID, title: name) else { return nil }
        selectedProjectID = projectID
        selectConversation(id: conversation.id)
        prompt = ""
        DispatchQueue.main.async { composerFocused = true }
        return conversation
    }

    private func duplicateConversation(id: UUID) {
        guard let copy = agentStore.duplicateConversation(id: id) else { return }
        selectConversation(id: copy.id)
    }

    private func deleteConversation(id: UUID) {
        runtime?.discardConversation(id)
        agentStore.deleteConversation(id: id)
    }

    private func beginRenameConversation(id: UUID) {
        guard let conversation = agentStore.snapshot.conversations.first(where: { $0.id == id }) else { return }
        renameTarget = RenameTarget(kind: .conversation, id: id, name: conversation.title)
    }

    private func selectConversation(id: UUID) {
        agentStore.snapshot.selectedConversationID = id
        agentStore.save()
        selectedMissionID = MissionWorkspaceSelection.missionID(
            forConversationID: id,
            in: missionStore?.missions ?? []
        )
        if selectedMissionID != nil {
            missionPanelExpanded = true
            if let mission = currentMission,
               MissionWorkspaceSelection.isSideConversation(id, of: mission) {
                missionPanelTab = .sideChat
            }
        } else {
            missionPanelExpanded = false
        }
        showingPaperWorkspace = false
        mainMode = .chat
    }

    private func selectWorkflow(id: UUID) {
        guard !isWorkflowBusy, let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == id }) else { return }
        workflowStore.select(id: id)
        activeWorkflow = workflow
        if workflow.projectID != nil { selectedProjectID = workflow.projectID }
        if mainMode == .chat || mainMode == .runs { mainMode = .canvas }
    }

    private func beginRenameWorkflow(id: UUID) {
        guard let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == id }) else { return }
        renameTarget = RenameTarget(kind: .workflow, id: id, name: workflow.name)
    }

    private func duplicateWorkflow(id: UUID) {
        guard !isWorkflowBusy, let workflow = workflowStore.snapshot.workflows.first(where: { $0.id == id }) else { return }
        let copy = workflowStore.duplicate(workflow)
        activeWorkflow = copy
        mainMode = .canvas
    }

    private func deleteWorkflow(id: UUID) {
        guard !isWorkflowBusy else { return }
        workflowStore.delete(id: id)
        if activeWorkflow?.id == id {
            activeWorkflow = workflowStore.selectedWorkflow
        }
        if workflowStore.snapshot.workflows.isEmpty { mainMode = .chat }
    }

    private var isWorkflowBusy: Bool {
        workflowExecution?.isRunning == true
    }

    private func runActiveWorkflow() {
        guard let activeWorkflow, let workflowExecution else { return }
        let normalized = workflowStore.upsert(activeWorkflow)
        self.activeWorkflow = normalized
        workflowExecution.run(workflow: normalized, runtime: runtime)
    }

    private func send() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let runtime else { return }

        let hasMission = selectedMissionID != nil || currentMission != nil
        if ResearchMissionTrigger.shouldStart(
            mode: composerMode,
            text: text,
            messageCount: conversation?.messages.count ?? 0,
            hasMission: hasMission,
            hasResources: !selectedPaperIDs.isEmpty || !selectedDatasetIDs.isEmpty || !pendingCanvasReferences.isEmpty
        ) {
            // 一句话不再直接创建并运行不可逆长任务：先进入任务确认页调整授权与预算。
            latestMissionContextPacket = nil
            missionDraft = MissionDraftRequest(
                question: text,
                conversationID: conversation?.id,
                paperNodeID: nil
            )
            prompt = ""
            return
        }

        guard let profile = resolveRunProfile(promptOnMissing: true) else { return }

        // Resolve the target before clearing the composer. On first launch
        // there may be no conversation yet; create it synchronously and use
        // its ID directly instead of relying on a view refresh or a naming
        // notification. This keeps the first click/Return exactly one send.
        let targetConversation: AgentConversation
        if let conversation {
            targetConversation = conversation
        } else {
            let title = String(text.prefix(24))
            guard let created = agentStore.createConversation(
                projectID: selectedProjectID,
                title: title.isEmpty ? "新对话" : title
            ) else { return }
            selectedMissionID = nil
            mainMode = .chat
            targetConversation = created
        }

        guard ComposerSubmissionPolicy.canSubmit(
            prompt: prompt,
            isRunning: runtime.state(for: targetConversation.id)?.isRunning == true
        ) else {
            // 运行中/待审批时保留输入框内容，避免“已清空但没发出去”。
            return
        }

        let context = makeAgentContext()
        latestMissionContextPacket = AgentContextBuilder.make(
            context: context,
            prompt: text,
            store: store,
            conversationID: targetConversation.id
        )
        prompt = ""
        draftCanvasReferences[targetConversation.id] = []
        runtime.send(prompt: text, conversation: targetConversation, context: context, profile: profile)
    }

    /// Creates a branch at the selected message's user turn, switches to it
    /// and regenerates that turn. The source conversation stays untouched.
    private func forkAndRegenerate(messageID: UUID) {
        guard let source = conversation,
              let runtime,
              !(runtime.state(for: source.id)?.isRunning ?? false),
              let branch = agentStore.forkConversation(id: source.id, atMessageID: messageID) else { return }
        selectConversation(id: branch.id)
        selectedProjectID = branch.projectID
        selectedPaperIDs = Set(branch.paperIDs)
        selectedDatasetIDs = Set(branch.datasetIDs)
        guard let profile = resolveRunProfile(promptOnMissing: true) else { return }
        runtime.regenerate(
            conversation: branch,
            context: makeAgentContext(),
            profile: profile
        )
    }

    private func makeAgentContext() -> AgentContext {
        let root = workspaceManager.rootURL ?? store.supportDirectory
        var memory: String?
        if let paperID = selectedPaperID,
           let paper = paperStore?.paper(id: paperID),
           let paperDirectory = try? paperStore?.directory(for: paper) {
            memory = try? String(contentsOf: paperDirectory.appendingPathComponent(PaperMemory.fileName), encoding: .utf8)
        }
        if memory == nil {
            let memoryURL = root.appendingPathComponent(MissionMemory.fileName)
            memory = try? String(contentsOf: memoryURL, encoding: .utf8)
        }
        return AgentContext(
            projectID: selectedProjectID,
            paperIDs: Array(selectedPaperIDs),
            datasetIDs: Array(selectedDatasetIDs),
            canvasReferences: pendingCanvasReferences,
            missionContext: missionContextForCurrentConversation,
            projectMemoryContext: (composerMode == "research" || currentMission != nil) ? memory : nil,
            reasoningEffort: agentStore.selectedProfile?.reasoningEffort
        )
    }

    private func referenceCanvasToChat(_ reference: CanvasContextReference) {
        canvasReferenceTarget = CanvasReferenceTargetRequest(reference: reference)
    }

    private func attachCanvasReference(_ reference: CanvasContextReference, to conversationID: UUID?) {
        let targetID: UUID
        if let conversationID,
           let target = agentStore.snapshot.conversations.first(where: { $0.id == conversationID }) {
            targetID = target.id
            if agentStore.snapshot.selectedConversationID != targetID {
                selectConversation(id: targetID)
            }
            if target.projectID == nil, let sourceProjectID = reference.source.projectID {
                agentStore.moveConversation(id: targetID, projectID: sourceProjectID)
                selectedProjectID = sourceProjectID
            } else {
                selectedProjectID = target.projectID
            }
            selectedPaperIDs = Set(target.paperIDs)
            selectedDatasetIDs = Set(target.datasetIDs)
        } else {
            guard let created = createConversation(
                named: "画布引用 · \(reference.title)",
                projectID: reference.source.projectID ?? selectedProjectID
            ) else { return }
            targetID = created.id
            selectedPaperIDs = []
            selectedDatasetIDs = []
        }

        var references = draftCanvasReferences[targetID] ?? []
        if let existingIndex = references.firstIndex(where: {
            $0.source.nodeID == reference.source.nodeID
                && $0.source.runID == reference.source.runID
                && $0.source.portID == reference.source.portID
                && $0.title == reference.title
        }) {
            references[existingIndex] = reference
        } else {
            references.append(reference)
        }
        draftCanvasReferences[targetID] = references
        DispatchQueue.main.async { composerFocused = true }
    }

    /// Returns the saved direct or Cloudflare profile, opening model settings
    /// when no usable selection exists.
    private func resolveRunProfile(promptOnMissing: Bool) -> ModelProfile? {
        guard let profile = agentStore.selectedProfile,
              !profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if promptOnMissing {
                settingsSection = .models
                showingSettings = true
            }
            return nil
        }
        return profile
    }
}

private struct WorkspaceCoreSheetsModifier: ViewModifier {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(WorkspaceManager.self) private var workspaceManager

    let cloudAccount: CloudSessionCoordinator
    @Binding var showingSettings: Bool
    @Binding var nameRequest: ResourceNameRequest?
    @Binding var canvasReferenceTarget: CanvasReferenceTargetRequest?
    @Binding var renameTarget: RenameTarget?
    @Binding var moveTarget: MoveTarget?
    @Binding var conversationPendingDeletion: AgentConversation?
    @Binding var projectPendingDeletion: ResearchProject?
    @Binding var settingsSection: AetherisSettingsSection
    let selectedProjectID: UUID?
    @Binding var pendingPromptAfterNaming: String?
    @Binding var pendingCanvasReferencesAfterNaming: [CanvasContextReference]
    @Binding var pendingTemplate: WorkflowTemplateKind?
    let onSwitchWorkspace: (URL) -> Void
    let commitNameRequest: (ResourceNameRequest) -> Void
    let attachCanvasReference: (CanvasContextReference, UUID?) -> Void
    let commitRename: (RenameTarget, String) -> Void
    let commitMove: (MoveTarget, UUID?) -> Void
    let deleteConversation: (UUID) -> Void
    let deleteProject: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showingSettings) {
                AetherisSettingsView(
                    section: settingsSection,
                    selectedProjectID: selectedProjectID,
                    cloudAccount: cloudAccount
                )
                .environment(agentStore)
                .environment(store)
                .environment(workspaceManager)
                .onReceive(NotificationCenter.default.publisher(for: .labCrewSwitchWorkspace)) { notification in
                    guard let url = notification.object as? URL else { return }
                    onSwitchWorkspace(url)
                }
            }
            .sheet(item: $nameRequest) { request in
                ResourceNameSheet(request: request, projects: store.projects) { completed in
                    commitNameRequest(completed)
                    nameRequest = nil
                } onCancel: {
                    pendingPromptAfterNaming = nil
                    pendingCanvasReferencesAfterNaming = []
                    pendingTemplate = nil
                    nameRequest = nil
                }
            }
            .sheet(item: $canvasReferenceTarget) { request in
                CanvasReferenceTargetSheet(
                    reference: request.reference,
                    conversations: agentStore.snapshot.conversations,
                    initialConversationID: agentStore.selectedConversation?.id,
                    onConfirm: { conversationID in
                        attachCanvasReference(request.reference, conversationID)
                        canvasReferenceTarget = nil
                    },
                    onCancel: { canvasReferenceTarget = nil }
                )
            }
            .sheet(item: $renameTarget) { target in
                RenameResourceSheet(title: "重命名\(target.kind.label)", initialName: target.name) { name in
                    commitRename(target, name)
                    renameTarget = nil
                } onCancel: { renameTarget = nil }
            }
            .sheet(item: $moveTarget) { target in
                MoveResourceSheet(title: target.kind.label, projects: store.projects, currentProjectID: target.projectID) { projectID in
                    commitMove(target, projectID)
                    moveTarget = nil
                } onCancel: { moveTarget = nil }
            }
            .confirmationDialog(
                "删除对话？",
                isPresented: Binding(
                    get: { conversationPendingDeletion != nil },
                    set: { if !$0 { conversationPendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除对话记录", role: .destructive) {
                    if let item = conversationPendingDeletion { deleteConversation(item.id) }
                    conversationPendingDeletion = nil
                }
                Button("取消", role: .cancel) { conversationPendingDeletion = nil }
            } message: {
                Text("只删除对话与审计关联，不删除项目资料、笔记或已生成的产物。此操作不可撤销。")
            }
            .confirmationDialog(
                "删除项目？",
                isPresented: Binding(
                    get: { projectPendingDeletion != nil },
                    set: { if !$0 { projectPendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除项目记录", role: .destructive, action: deleteProject)
                Button("取消", role: .cancel) { projectPendingDeletion = nil }
            } message: {
                Text("项目下的 PDF/CSV 文件和已保存产物会保留在工作区；对话与工作流不会自动删除，但会变为未归类。")
            }
    }
}

private struct WorkspaceResourceSheetsModifier: ViewModifier {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(WorkflowStore.self) private var workflowStore
    @Environment(WindowManager.self) private var windows

    @Binding var selectedPaperIDs: Set<UUID>
    @Binding var selectedDatasetIDs: Set<UUID>
    @Binding var showingResourcePicker: Bool
    @Binding var showingResources: Bool
    @Binding var showingWorkflowTemplates: Bool
    @Binding var workflowPendingDeletion: ResearchWorkflow?
    @Binding var showingSearch: Bool
    @Binding var showingTeams: Bool
    @Binding var citationTarget: CitationTarget?
    @Binding var artifactPreview: MissionArtifactPreviewRequest?
    @Binding var showingWorkflowUnavailable: Bool
    @Binding var settingsSection: AetherisSettingsSection
    @Binding var nameRequest: ResourceNameRequest?
    @Binding var pendingTemplate: WorkflowTemplateKind?
    @Binding var selectedProjectID: UUID?
    let deleteWorkflow: (UUID) -> Void
    let selectConversation: (UUID) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showingResourcePicker) {
                ContextPickerView(
                    selectedPaperIDs: $selectedPaperIDs,
                    selectedDatasetIDs: $selectedDatasetIDs,
                    projectID: selectedProjectID
                )
                .environment(store)
            }
            .sheet(isPresented: $showingResources) {
                LegacyResourceHubView()
                    .environment(store)
                    .environment(agentStore)
                    .environment(workflowStore)
                    .environment(windows)
            }
            .sheet(isPresented: $showingWorkflowTemplates) {
                WorkflowTemplatePicker { template in
                    showingWorkflowTemplates = false
                    pendingTemplate = template
                    nameRequest = ResourceNameRequest(
                        kind: .workflow,
                        projectID: selectedProjectID,
                        field: store.settings.researchField,
                        onCommit: { _, _, _ in }
                    )
                }
            }
            .confirmationDialog(
                "删除工作流？",
                isPresented: Binding(
                    get: { workflowPendingDeletion != nil },
                    set: { if !$0 { workflowPendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除工作流与运行摘要", role: .destructive) {
                    if let workflow = workflowPendingDeletion { deleteWorkflow(workflow.id) }
                    workflowPendingDeletion = nil
                }
                Button("取消", role: .cancel) { workflowPendingDeletion = nil }
            } message: {
                Text("工作流定义将被移除；已保存的运行产物文件保留在本机。此操作不可撤销。")
            }
            .sheet(isPresented: $showingSearch) {
                CodexConversationSearch { id in
                    selectConversation(id)
                    showingSearch = false
                }
                .environment(agentStore)
            }
            .sheet(item: $artifactPreview) { request in
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text(request.title).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("完成") { artifactPreview = nil }
                            .keyboardShortcut(.escape, modifiers: [])
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    Divider()
                    DocumentPreviewView(url: request.url, allowedRoot: request.root)
                }
                .frame(minWidth: 820, minHeight: 600)
            }
            .sheet(item: $citationTarget) { target in
                CitationReaderView(target: target)
                    .environment(store)
            }
            .alert("插件与自动化尚未开放", isPresented: $showingWorkflowUnavailable) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("节点画布与工作流已可使用；MCP/第三方插件、自动规划和定时自动化将在后续阶段开放。")
            }
            .environment(\.openURL, OpenURLAction { url in
                guard let target = CitationRenderer.parse(url) else { return .systemAction }
                citationTarget = target
                return .handled
            })
    }
}

struct CanvasReferenceTargetRequest: Identifiable {
    let id = UUID()
    let reference: CanvasContextReference
}

/// 一句话触发的长任务先落到确认页；用户确认授权与预算后才创建 Mission。
struct MissionDraftRequest: Identifiable {
    let id = UUID()
    let question: String
    let conversationID: UUID?
    let paperNodeID: String?
}

private struct CanvasReferenceTargetSheet: View {
    let reference: CanvasContextReference
    let conversations: [AgentConversation]
    let initialConversationID: UUID?
    let onConfirm: (UUID?) -> Void
    let onCancel: () -> Void

    @State private var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("引用到对话")
                .font(.system(size: 15, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text(reference.title)
                    .font(.system(size: 11.5, weight: .medium))
                Text("仅注入这份节点输出及来源，不携带整张画布或其他节点。")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))

            Picker("目标对话", selection: $selection) {
                Text("新建对话").tag(UUID?.none)
                ForEach(conversations) { conversation in
                    Text(conversation.title).tag(Optional(conversation.id))
                }
            }
            .labelsHidden()

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("添加到输入区") {
                    onConfirm(selection)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 430)
        .background(CodexTheme.background)
        .onAppear {
            selection = initialConversationID ?? conversations.first?.id
        }
    }
}

enum RenameTargetKind: String {
    case project = "项目"
    case conversation = "对话"
    case workflow = "工作流"

    var label: String { rawValue }
}

struct RenameTarget: Identifiable {
    let id: UUID
    let kind: RenameTargetKind
    let name: String

    init(kind: RenameTargetKind, id: UUID, name: String) {
        self.id = id
        self.kind = kind
        self.name = name
    }
}

struct MoveTarget: Identifiable {
    let id: UUID
    let kind: RenameTargetKind
    let name: String
    let projectID: UUID?

    init(kind: RenameTargetKind, id: UUID, name: String, projectID: UUID?) {
        self.id = id
        self.kind = kind
        self.name = name
        self.projectID = projectID
    }
}

private struct CodexTopBar: View {
    let projects: [ResearchProject]
    @Binding var selectedProjectID: UUID?
    @Binding var isSidebarVisible: Bool
    var reducedMotion: Bool = false
    let projectName: String
    let conversationTitle: String
    @Binding var mainMode: CodexMainMode
    let isMissionWorkspaceVisible: Bool
    let hasMissionWorkspace: Bool
    let onToggleMissionWorkspace: () -> Void
    @Binding var showingResources: Bool
    @Binding var showingModelSettings: Bool
    var conversationID: UUID?
    var onDuplicateConversation: ((UUID) -> Void)?
    var onRenameConversation: ((UUID) -> Void)?

    private func toggleSidebar() {
        if reducedMotion {
            isSidebarVisible.toggle()
        } else {
            withAnimation(.easeOut(duration: 0.16)) { isSidebarVisible.toggle() }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            topBar(compact: false)
            topBar(compact: true)
        }
        .padding(.horizontal, 16)
        .frame(height: CodexTheme.topBarHeight)
        .background(.bar)
        .background(CodexTheme.inspector.opacity(0.88))
    }

    private func topBar(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 10) {
            CodexIconButton(systemImage: "sidebar.leading", help: "显示或隐藏侧栏") {
                toggleSidebar()
            }

            Menu {
                ForEach(projects) { project in
                    Button(project.name) { selectedProjectID = project.id }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(projectName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: compact ? 132 : 220)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CodexTheme.text)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)

            if !compact {
                Text("/")
                    .foregroundStyle(CodexTheme.tertiary)
                Text(conversationTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(CodexTheme.secondary)
                    .frame(maxWidth: 180, alignment: .leading)
            }

            Spacer(minLength: 8)

            if compact {
                Menu {
                    ForEach(CodexMainMode.allCases) { mode in
                        Button(mode.rawValue) { mainMode = mode }
                    }
                } label: {
                    Text(mainMode.rawValue)
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).stroke(CodexTheme.border) }
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("主视图模式")
            } else {
                HStack(spacing: 2) {
                    ForEach(CodexMainMode.allCases) { mode in
                        Button {
                            mainMode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 10.5))
                                .foregroundStyle(mainMode == mode ? CodexTheme.selectedText : CodexTheme.secondary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 28)
                                .background(mainMode == mode ? CodexTheme.input : .clear, in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    if mainMode == mode {
                                        RoundedRectangle(cornerRadius: 5).stroke(CodexTheme.border)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
            }

            CodexIconButton(systemImage: "folder", help: "资源管理") { showingResources = true }
            if let conversationID {
                Menu {
                    Button("重命名对话") { onRenameConversation?(conversationID) }
                    Button("复制对话") { onDuplicateConversation?(conversationID) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CodexTheme.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("对话操作")
                .accessibilityLabel("当前对话更多操作")
            }
            CodexIconButton(systemImage: "slider.horizontal.3", help: "模型设置") { showingModelSettings = true }
            if hasMissionWorkspace {
                CodexIconButton(
                    systemImage: "sidebar.trailing",
                    help: isMissionWorkspaceVisible ? "收起任务工作区" : "展开任务工作区"
                ) {
                    onToggleMissionWorkspace()
                }
            }
        }
    }
}

private struct CodexWorkflowPlaceholder: View {
    let mode: CodexMainMode
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 34, weight: .ultraLight))
                .foregroundStyle(CodexTheme.tertiary)
            Text("\(mode.rawValue)工作流正在接入")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(CodexTheme.text)
            Text("节点画布、类型连线、真实 DAG 执行和多分支并排将按实施任务依次出现。\n当前版本不会用静态演示节点替代可运行工作流。")
                .font(.system(size: 11.5))
                .foregroundStyle(CodexTheme.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
            CodexButton(title: "返回对话", systemImage: "chevron.left", action: onBack)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

private struct WorkflowRenameView: View {
    @Binding var name: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名工作流").font(.system(size: 15, weight: .semibold))
            TextField("工作流名称", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(9)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
                .onSubmit(save)
            HStack {
                Spacer()
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 390)
        .background(CodexTheme.background)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
    }
}

private struct CodexConversationSearch: View {
    @Environment(AgentStore.self) private var agentStore
    @Environment(\.dismiss) private var dismiss
    let onSelect: (UUID) -> Void
    @State private var query = ""

    private var results: [AgentConversation] {
        guard !query.isEmpty else { return agentStore.snapshot.conversations }
        return agentStore.snapshot.conversations.filter { conversation in
            conversation.title.localizedCaseInsensitiveContains(query) ||
            conversation.messages.contains { $0.content.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(CodexTheme.tertiary)
                TextField("搜索会话与消息", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                Button("取消") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(CodexTheme.secondary)
            }
            .padding(16)
            Divider().overlay(CodexTheme.border)
            List(results) { conversation in
                Button { onSelect(conversation.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(conversation.title).font(.system(size: 12.5))
                        Text(conversation.messages.last?.content ?? "暂无消息")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CodexTheme.tertiary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .scrollContentBackground(.hidden)
            .background(CodexTheme.background)
        }
        .frame(width: 580, height: 460)
        .background(CodexTheme.background)
    }
}

extension Notification.Name {
    static let researchOSQuickOpen = Notification.Name("ResearchOSQuickOpen")
    static let labCrewFocusWorkflowNode = Notification.Name("LabCrewFocusWorkflowNode")
}
