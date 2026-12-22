import SwiftUI
import AppKit

struct AetherisSettingsView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(WorkspaceManager.self) private var workspaceManager
    @Environment(\.dismiss) private var dismiss

    @State private var section: AetherisSettingsSection
    @State private var selectedProjectID: UUID?
    @State private var updateManager: AppUpdateManager
    @State private var cloudAccount: CloudSessionCoordinator
    private let runtime: AgentRuntime?

    @State private var searchText = ""
    @State private var focusFeatureID: String?
    @State private var showingSwitchConfirmation = false
    @State private var pendingWorkspace: URL?
    @State private var showingAccountLogin = false
    @State private var showingReportProblem = false
    @State private var accountMode: AccountAuthMode = .login
    @State private var accountEmail = ""
    @State private var accountPassword = ""
    @State private var accountDisplayName = ""
    @State private var accountInviteToken = ""

    @State private var runRecords: [AgentRunRecord] = []
    @State private var missions: [ResearchMission] = []
    @State private var memoryFiles: [SettingsMemoryFile] = []
    @State private var cacheText = "尚未统计"
    @State private var hookCount = 0
    @State private var diagnosis: SettingsDiagnosisState = .idle
    @State private var pythonRuntime: PythonRuntime?
    @State private var isDetectingPython = false
    @State private var settingsNotice: String?
    @State private var showingNotice = false
    @State private var legacyConnectionItems: [LegacyConnectionDataItem] = []
    @State private var pendingLegacyCleanup: LegacyConnectionDataItem?
    @State private var pendingDeviceRevoke: CloudDeviceRecord?
    @State private var showingLogoutAllDevices = false
    @State private var showingAccountDeletion = false
    @State private var accountDeletionPassword = ""
    @State private var showingRemoveAllKeys = false
    @AppStorage("AetherisAccountDisplayName") private var localAccountName = "本地研究者"

    private enum AccountAuthMode: String, CaseIterable, Identifiable {
        case login = "登录"
        case register = "注册"
        var id: String { rawValue }
    }

    init(
        section: AetherisSettingsSection = .general,
        selectedProjectID: UUID? = nil,
        updateManager: AppUpdateManager? = nil,
        cloudAccount: CloudSessionCoordinator? = nil,
        runtime: AgentRuntime? = nil
    ) {
        _section = State(initialValue: section)
        _selectedProjectID = State(initialValue: selectedProjectID)
        _updateManager = State(initialValue: updateManager ?? AppUpdateManager())
        _cloudAccount = State(initialValue: cloudAccount ?? CloudSessionCoordinator.shared)
        self.runtime = runtime
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 240)
                .background(CodexTheme.sidebar)
            Divider().overlay(CodexTheme.border)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CodexTheme.background)
        }
        .frame(
            minWidth: 1100, idealWidth: 1240, maxWidth: .infinity,
            minHeight: 700, idealHeight: 800, maxHeight: .infinity
        )
        .preferredColorScheme(store.settings.appearance.colorScheme)
        .tint(CodexTheme.accent)
        .environment(\.labCrewFontSize, store.settings.fontSize)
        .environment(\.labCrewReduceMotion, store.settings.reducedMotion)
        .environment(\.settingsFocusFeatureID, focusFeatureID)
        .onChange(of: store.settings) { _, settings in
            CodexTheme.update(settings: settings)
            store.save()
        }
        .onAppear {
            CodexTheme.update(settings: store.settings)
            if selectedProjectID == nil { selectedProjectID = store.projects.first?.id }
            reloadLocalData()
            legacyConnectionItems = LegacyConnectionDataCleaner.preview()
            if section == .runtime { detectPythonRuntime() }
            Task { await cloudAccount.restore() }
        }
        .onChange(of: section) { _, newValue in
            searchText = ""
            if newValue == .runtime { detectPythonRuntime() }
            if newValue == .memory { scanMemoryFiles() }
            if newValue == .needsMe { reloadRunHistory() }
            if newValue == .network, cloudAccount.isSignedIn {
                Task { try? await cloudAccount.fetchDevices() }
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))) { _ in
            guard store.settings.appearance == .system else { return }
            CodexTheme.update(settings: store.settings)
        }
        .onReceive(NotificationCenter.default.publisher(for: .labCrewShowSettings)) { notification in
            if let requested = notification.object as? AetherisSettingsSection {
                section = requested
                focusFeatureID = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSShowAccount)) { _ in
            section = .account
            focusFeatureID = nil
            if cloudAccount.user == nil { showingAccountLogin = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .labCrewCloseSettings)) { _ in finishAndDismiss() }
        .confirmationDialog(
            "清理旧远程连接数据？",
            isPresented: Binding(
                get: { pendingLegacyCleanup != nil },
                set: { if !$0 { pendingLegacyCleanup = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除控制平面数据", role: .destructive) {
                guard let item = pendingLegacyCleanup else { return }
                do {
                    try LegacyConnectionDataCleaner.remove(item)
                    legacyConnectionItems = LegacyConnectionDataCleaner.preview()
                    settingsNotice = "已删除 \(item.directoryName)/control-plane；工作区和密钥未改动。"
                } catch {
                    settingsNotice = ModelErrorSanitizer.displayMessage(for: error)
                }
                pendingLegacyCleanup = nil
                showingNotice = true
            }
            Button("取消", role: .cancel) { pendingLegacyCleanup = nil }
        } message: {
            Text(pendingLegacyCleanup.map { "\($0.summary)\n此操作只删除旧 Node 控制平面数据，且不可恢复。" } ?? "")
        }
        .confirmationDialog("切换工作区？", isPresented: $showingSwitchConfirmation, titleVisibility: .visible) {
            Button("保存并切换") {
                guard let pendingWorkspace else { return }
                NotificationCenter.default.post(name: .labCrewSwitchWorkspace, object: pendingWorkspace)
                dismiss()
            }
            Button("取消", role: .cancel) { pendingWorkspace = nil }
        } message: {
            Text("当前对话、工作流与运行记录会先保存，正在执行的任务会被取消。新工作区使用独立资料与会话，不会复制当前文件。")
        }
        .sheet(isPresented: $showingAccountLogin) { accountLoginSheet }
        .sheet(isPresented: $showingAccountDeletion) { accountDeletionSheet }
        .sheet(isPresented: $showingReportProblem) { reportProblemSheet }
        .confirmationDialog(
            "吊销这台设备？",
            isPresented: Binding(
                get: { pendingDeviceRevoke != nil },
                set: { if !$0 { pendingDeviceRevoke = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("吊销设备", role: .destructive) {
                guard let device = pendingDeviceRevoke else { return }
                Task {
                    do { try await cloudAccount.revokeDevice(device.id) }
                    catch {
                        settingsNotice = SecurityRedactor.redact(error.localizedDescription)
                        showingNotice = true
                    }
                    pendingDeviceRevoke = nil
                }
            }
            Button("取消", role: .cancel) { pendingDeviceRevoke = nil }
        } message: {
            Text("该设备的访问与刷新会话将立即失效；不影响其他设备。")
        }
        .confirmationDialog("清除所有模型 API Key？", isPresented: $showingRemoveAllKeys, titleVisibility: .visible) {
            Button("清除全部 Key", role: .destructive) {
                do {
                    try agentStore.removeAllAPIKeys()
                    settingsNotice = "已删除所有模型配置的 Keychain 密钥。"
                } catch {
                    settingsNotice = "部分密钥未能删除：\(SecurityRedactor.redact(error.localizedDescription))"
                }
                showingNotice = true
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作只删除 API Key，不删除模型配置、云端会话或研究数据；之后调用直连模型需要重新输入 Key。")
        }
        .confirmationDialog("退出所有设备？", isPresented: $showingLogoutAllDevices, titleVisibility: .visible) {
            Button("全部退出", role: .destructive) {
                Task {
                    do { try await cloudAccount.logoutAllDevices() }
                    catch {
                        settingsNotice = SecurityRedactor.redact(error.localizedDescription)
                        showingNotice = true
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("包括当前 Mac 在内的所有设备都需要重新登录。")
        }
        .alert("导入结果", isPresented: $showingNotice) {
            Button("好") {}
        } message: {
            Text(settingsNotice ?? "")
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { finishAndDismiss() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .medium))
                    Text("返回应用")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(CodexTheme.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 17)
            .padding(.top, 18)
            .padding(.bottom, 14)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.tertiary)
                TextField("搜索设置…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(CodexTheme.tertiary)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 31)
            .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sidebarSections
            } else {
                searchResults
            }

            Divider().overlay(CodexTheme.border)
            HStack(spacing: 8) {
                Button { showingReportProblem = true } label: {
                    Label("报告问题", systemImage: "questionmark.circle")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(CodexTheme.secondary)
                Spacer()
                Button("完成") { finishAndDismiss() }
                    .controlSize(.small)
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 16)
            .frame(height: 43)
        }
    }

    private var sidebarSections: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsCatalog.groupOrder, id: \.self) { group in
                    let items = AetherisSettingsSection.allCases.filter { $0.group == group }
                    if !items.isEmpty {
                        Text(group)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(CodexTheme.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.top, group == "个人" ? 3 : 13)
                            .padding(.bottom, 4)
                        ForEach(items) { item in
                            sidebarButton(item)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .scrollIndicators(.never)
    }

    private func sidebarButton(_ item: AetherisSettingsSection) -> some View {
        Button {
            section = item
            focusFeatureID = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.symbol)
                    .font(.system(size: 11.5))
                    .frame(width: 17)
                    .foregroundStyle(section == item ? CodexTheme.text : CodexTheme.secondary)
                Text(item.title)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                Spacer(minLength: 3)
                if let badge = item.badge {
                    SettingsBadge(text: badge.rawValue, kind: badge == .new ? .new : .beta)
                }
            }
            .foregroundStyle(section == item ? CodexTheme.text : CodexTheme.secondary)
            .padding(.horizontal, 9)
            .frame(minHeight: 30)
            .background(section == item ? CodexTheme.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if section == item {
                    RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.accent.opacity(0.16))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(SettingsCatalog.page(item)?.subtitle ?? item.title)
        .accessibilityIdentifier("settings.section.\(item.rawValue)")
    }

    private var searchResults: some View {
        let results = SettingsCatalog.search(searchText)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if results.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("没有匹配的设置")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(CodexTheme.text)
                        Text("尝试“产物”“快捷键”“记忆”“Git”或“网络”。")
                            .font(.system(size: 10))
                            .foregroundStyle(CodexTheme.secondary)
                    }
                    .padding(14)
                } else {
                    Text("\(results.count) 个结果")
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.tertiary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                    ForEach(Array(results.prefix(80))) { result in
                        Button {
                            focusFeatureID = result.featureID
                            section = result.section
                            searchText = ""
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(CodexTheme.text)
                                    .lineLimit(1)
                                Text("\(result.section.title) · \(result.detail)")
                                    .font(.system(size: 9))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
    }

    // MARK: Detail routing

    @ViewBuilder
    private var detail: some View {
        switch section {
        case .profile:
            SettingsProfilePage(
                account: accountPresentation,
                cloudAccount: cloudAccount,
                stats: usageStats,
                onLogout: { Task { await cloudAccount.logout(); reloadLocalData() } },
                onOpenAccount: { showingAccountLogin = true }
            )
        case .general:
            SettingsGeneralPage()
        case .needsMe:
            SettingsNeedsMePage(
                summary: needsMeSummary,
                cacheText: cacheText,
                onRefresh: reloadRunHistory,
                onClearDismissed: clearDismissedInterruptedHints,
                onOpenItem: openNeedsMe,
                onOpenApprovals: {
                    if let item = needsMeSummary.items.first(where: { $0.kind == .approval }) {
                        openNeedsMe(item)
                    } else {
                        settingsNotice = "当前没有未解决的审批。"
                        showingNotice = true
                    }
                }
            )
        case .modes:
            SettingsModesPage()
        case .monitoring:
            SettingsMonitoringPage()
        case .appearance:
            SettingsAppearancePage()
        case .memory:
            SettingsMemoryPage(
                files: memoryFiles,
                onRefresh: scanMemoryFiles,
                onReveal: { SettingsDiagnostics.reveal($0.url) },
                onDelete: deleteMemoryFile
            )
        case .dataImport:
            SettingsDataImportPage(
                projectID: selectedProjectID,
                onImport: importData
            )
        case .network:
            SettingsNetworkPage(
                baseURL: cloudAccount.baseURL,
                profiles: gatewaySummaries,
                diagnosis: diagnosis,
                onDiagnose: runNetworkDiagnosis,
                legacyItems: legacyConnectionItems,
                onCleanLegacy: { pendingLegacyCleanup = legacyConnectionItems.first },
                devices: cloudAccount.devices,
                onRevokeDevice: { pendingDeviceRevoke = $0 },
                onLogoutAllDevices: { showingLogoutAllDevices = true },
                onDeleteAccount: {
                    accountDeletionPassword = ""
                    showingAccountDeletion = true
                },
                cloudAccountSignedIn: cloudAccount.isSignedIn,
                modelProfileCount: agentStore.snapshot.profiles.count,
                onRemoveAllAPIKeys: { showingRemoveAllKeys = true },
                onClearAudit: {
                    agentStore.clearAuditEvents()
                    settingsNotice = "本地审计记录已清除。"
                    showingNotice = true
                }
            )
        case .research:
            SettingsResearchPage()
        case .workspace:
            SettingsWorkspacePage(onSwitch: requestWorkspaceSwitch)
        case .execution:
            SettingsExecutionPage(runtime: runtime, cloudAccount: cloudAccount)
        case .runtime:
            SettingsRuntimePage(
                runtime: pythonRuntime,
                isDetecting: isDetectingPython,
                onDetect: detectPythonRuntime
            )
        case .browser:
            SettingsBrowserPage()
        case .shortcuts:
            SettingsShortcutsPage()
        case .about:
            SettingsAboutPage(updateManager: updateManager)
        case .models:
            ModelSettingsView()
        case .hooks, .agents, .teams, .workspaceIndex:
            SettingsGenericCatalogPage(section: section)
                .environment(\.settingsCatalogMetrics, catalogMetrics)
        default:
            SettingsGenericCatalogPage(section: section)
        }
    }

    private var accountPresentation: AccountPresentation {
        AccountPresentation.make(
            user: cloudAccount.isSignedIn ? cloudAccount.user : nil,
            localDisplayName: localAccountName,
            credits: cloudAccount.credits,
            creditsKnown: cloudAccount.user != nil
        )
    }

    private var needsMeSummary: NeedsMeSummary {
        NeedsMeBuilder.build(runs: runRecords, missions: missions, settings: store.settings)
    }

    private var usageStats: SettingsUsageStats {
        let modelCalls = missions.reduce(0) { $0 + $1.usage.modelCalls }
        let completedEvents = runRecords.reduce(0) { total, run in
            total + run.events.filter { $0.kind == AgentRunEvent.Kind.modelCompleted }.count
        }
        return SettingsUsageStats(
            missionCount: missions.count,
            runCount: runRecords.count,
            modelCalls: modelCalls > 0 ? modelCalls : completedEvents,
            artifactCount: missions.reduce(0) { $0 + $1.artifacts.count }
        )
    }

    private var gatewaySummaries: [SettingsGatewaySummary] {
        agentStore.snapshot.profiles.map { profile in
            let endpoint: String
            if let url = URL(string: profile.baseURL) {
                endpoint = "\(url.host ?? profile.baseURL)\(url.path)"
            } else {
                endpoint = profile.baseURL
            }
            return SettingsGatewaySummary(
                id: profile.id,
                name: profile.name,
                endpoint: endpoint,
                isEnabled: profile.isEnabled
            )
        }
    }

    private var catalogMetrics: [String: String] {
        switch section {
        case .hooks:
            return ["hooks.count": "\(hookCount)"]
        case .agents:
            let running = runRecords.contains { $0.status == .running }
            return ["agents.main": running ? "本地运行中" : "本地待命"]
        case .teams:
            let count = agentStore.snapshot.teams.count
            return ["teams.legacy": count == 0 ? "暂无旧团队" : "\(count) 个已保存团队"]
        case .workspaceIndex:
            return [
                "workspaceIndex.path": store.supportDirectory.path,
                "workspaceIndex.documents": "\(store.papers.count) 篇论文 · \(store.datasets.count) 个数据集"
            ]
        default:
            return [:]
        }
    }

    // MARK: Local data

    private func reloadLocalData() {
        reloadRunHistory()
        loadMissions()
        scanMemoryFiles()
        hookCount = Self.countHooks(in: store.supportDirectory)
    }

    private func reloadRunHistory() {
        let url = store.supportDirectory.appendingPathComponent("Runs/agent-runs.json")
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let snapshot = try? decoder.decode(SettingsRunHistorySnapshot.self, from: data) {
                runRecords = snapshot.runs
            } else {
                runRecords = []
                cacheText = "运行历史文件存在但无法解析；原文件未删除，也不会把它误报为 0 条记录。"
                return
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? Int64((try? Data(contentsOf: url))?.count ?? 0)
            let count = runRecords.count
            cacheText = "\(count) 条运行记录，约 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))；仅统计 agent-runs.json，不含会话正文与研究产物。"
        } else {
            runRecords = []
            cacheText = "0 条运行记录，0 KB；尚未生成 Runs/agent-runs.json。"
        }
    }

    private func loadMissions() {
        let url = store.supportDirectory.appendingPathComponent("missions.json")
        guard let data = try? Data(contentsOf: url) else {
            missions = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        missions = (try? decoder.decode([ResearchMission].self, from: data)) ?? []
    }

    private func scanMemoryFiles() {
        let root = store.supportDirectory.appendingPathComponent("Missions", isDirectory: true)
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            memoryFiles = []
            return
        }
        var found: [SettingsMemoryFile] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent == MissionMemory.fileName else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            let missionID = url.deletingLastPathComponent().lastPathComponent
            let mission = missions.first { $0.id.uuidString == missionID }
            let taskCount = mission?.tasks.count ?? 0
            found.append(SettingsMemoryFile(
                id: url.path,
                missionID: UUID(uuidString: missionID) ?? UUID(),
                missionName: mission?.question ?? "任务 \(String(missionID.prefix(8)))",
                url: url,
                modifiedAt: values?.contentModificationDate ?? .distantPast,
                fileCountDescription: "1 个记忆文件 · \(taskCount) 个任务节点"
            ))
        }
        memoryFiles = found.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    private func deleteMemoryFile(_ file: SettingsMemoryFile) {
        let root = store.supportDirectory.appendingPathComponent("Missions", isDirectory: true).standardizedFileURL
        let target = file.url.standardizedFileURL
        guard target.lastPathComponent == MissionMemory.fileName,
              target.path.hasPrefix(root.path + "/") else {
            settingsNotice = "已拒绝删除：文件不在当前工作区 Missions 目录。"
            showingNotice = true
            return
        }
        do {
            try FileManager.default.removeItem(at: target)
            memoryFiles.removeAll { $0.id == file.id }
            settingsNotice = "已删除所选 PROJECT_MEMORY.md；其他任务文件未改动。"
        } catch {
            settingsNotice = "删除失败：\(error.localizedDescription)"
        }
        showingNotice = true
    }

    private func clearDismissedInterruptedHints() {
        UserDefaults.standard.removeObject(forKey: "LabCrewDismissedInterruptedRuns")
        settingsNotice = "已清除中断运行的忽略标记；运行历史与研究文件未删除。"
        showingNotice = true
    }

    private func openNeedsMe(_ item: NeedsMeItem) {
        guard let conversationID = item.conversationID,
              agentStore.snapshot.conversations.contains(where: { $0.id == conversationID }) else {
            settingsNotice = "该事项关联的会话不存在；请从运行记录或任务列表查看。"
            showingNotice = true
            return
        }
        agentStore.snapshot.selectedConversationID = conversationID
        agentStore.save()
        finishAndDismiss()
    }

    // MARK: Actions

    private func finishAndDismiss() {
        if agentStore.selectedProfile == nil {
            UserDefaults.standard.set(true, forKey: "LabCrewDidDismissModelPrompt")
        }
        NotificationCenter.default.post(name: .labCrewModelSettingsDidFinish, object: nil)
        dismiss()
    }

    private func requestWorkspaceSwitch(_ url: URL) {
        guard url != store.supportDirectory else { return }
        pendingWorkspace = url
        showingSwitchConfirmation = true
    }

    private func detectPythonRuntime() {
        guard !isDetectingPython else { return }
        isDetectingPython = true
        Task { @MainActor in
            pythonRuntime = await PythonRuntimeDetector().detect(forceRefresh: true)
            isDetectingPython = false
        }
    }

    private func importData(_ kind: SettingsImportKind) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        switch kind {
        case .pdf:
            panel.allowedContentTypes = [.pdf]
            panel.message = "导入 PDF 到当前工作区文献库"
        case .dataset:
            panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText]
            panel.message = "导入 CSV / TSV 到当前工作区数据集"
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        var succeeded = 0
        var failures: [String] = []
        for url in panel.urls {
            do {
                switch kind {
                case .pdf:
                    _ = try store.importPaper(from: url, projectID: selectedProjectID)
                case .dataset:
                    _ = try store.importDataset(from: url, projectID: selectedProjectID)
                }
                succeeded += 1
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        settingsNotice = succeeded > 0
            ? "已导入 \(succeeded) 个文件。" + (failures.isEmpty ? "" : " \(failures.count) 个失败：\(failures.joined(separator: "；"))")
            : "导入失败：\(failures.joined(separator: "；"))"
        showingNotice = true
    }

    private func runNetworkDiagnosis() {
        guard !diagnosis.isRunning else { return }
        diagnosis = .running
        let baseURL = cloudAccount.baseURL
        Task { @MainActor in
            var request = URLRequest(url: baseURL.appendingPathComponent("v1/health"))
            request.httpMethod = "GET"
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status) {
                    diagnosis = .success("最近一次真实检查：HTTP \(status) · \(Date().formatted(date: .omitted, time: .standard))；仅请求 /v1/health。")
                } else {
                    diagnosis = .failure("中继返回 HTTP \(status)。")
                }
            } catch {
                diagnosis = .failure(ModelErrorSanitizer.displayMessage(for: error))
            }
        }
    }

    private static func countHooks(in root: URL) -> Int {
        let candidates = [
            root.appendingPathComponent("hooks.json"),
            root.appendingPathComponent(".aetheris/hooks.json")
        ]
        var total = 0
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            total += hookCount(in: object)
        }
        return total
    }

    private static func hookCount(in object: Any) -> Int {
        if let array = object as? [[String: Any]] {
            return array.reduce(0) { partial, item in
                if let hooks = item["hooks"] as? [[String: Any]] { return partial + hooks.count }
                return partial + (item["command"] != nil ? 1 : 0)
            }
        }
        if let dictionary = object as? [String: Any] {
            if let hooks = dictionary["hooks"] { return hookCount(in: hooks) }
            if dictionary["command"] != nil { return 1 }
            return dictionary.values.reduce(0) { $0 + hookCount(in: $1) }
        }
        if let array = object as? [Any] {
            return array.reduce(0) { $0 + hookCount(in: $1) }
        }
        return 0
    }

    // MARK: Account / report sheets

    private var accountLoginSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("可选云端账户")
                .font(.system(size: 18, weight: .semibold))
            Text("不登录也可使用本地工作区。小范围内测采用邀请制；云端模型免费但必须登录，购买、充值和套餐入口当前不可用。")
                .font(.system(size: 11)).foregroundStyle(CodexTheme.secondary)
            Picker("", selection: $accountMode) {
                ForEach(AccountAuthMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            TextField("邮箱", text: $accountEmail).textFieldStyle(.roundedBorder).textContentType(.emailAddress)
            if accountMode == .register {
                TextField("称呼（可选）", text: $accountDisplayName).textFieldStyle(.roundedBorder)
                SecureField("内测邀请码", text: $accountInviteToken).textFieldStyle(.roundedBorder)
            }
            SecureField(accountMode == .register ? "新密码（至少 15 位）" : "密码", text: $accountPassword).textFieldStyle(.roundedBorder).onSubmit(submitAccountAuth)
            if let error = cloudAccount.lastError {
                Text(error).font(.system(size: 10)).foregroundStyle(.red).textSelection(.enabled)
            } else if let message = cloudAccount.message {
                Text(message).font(.system(size: 10)).foregroundStyle(CodexTheme.green)
            }
            HStack {
                Spacer()
                Button("取消") { showingAccountLogin = false }.keyboardShortcut(.cancelAction)
                Button {
                    submitAccountAuth()
                } label: {
                    if cloudAccount.isBusy { ProgressView().controlSize(.small) }
                    else { Text(accountMode == .login ? "登录" : "创建账户") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(cloudAccount.isBusy || accountEmail.isEmpty || accountPassword.count < (accountMode == .register ? 15 : 1) || (accountMode == .register && accountInviteToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(24)
        .frame(width: 430)
        .background(CodexTheme.background)
    }

    private func submitAccountAuth() {
        guard accountPassword.count >= (accountMode == .register ? 15 : 1) else { return }
        let email = accountEmail
        let password = accountPassword
        let name = accountDisplayName
        let invite = accountInviteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        accountPassword = ""
        Task {
            switch accountMode {
            case .login: await cloudAccount.login(email: email, password: password)
            case .register: await cloudAccount.register(email: email, password: password, displayName: name, inviteToken: invite)
            }
            if cloudAccount.user != nil { showingAccountLogin = false }
        }
    }

    private var accountDeletionSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("删除云端账户？").font(.system(size: 18, weight: .semibold))
            Text("此操作会吊销全部设备并删除云端认证资料，不能撤销。本地工作区、论文、任务和模型 API Key 不会被删除。")
                .font(.system(size: 11)).foregroundStyle(CodexTheme.secondary)
            SecureField("请输入当前密码以确认", text: $accountDeletionPassword)
                .textFieldStyle(.roundedBorder)
            if let error = cloudAccount.lastError {
                Text(error).font(.system(size: 10)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { showingAccountDeletion = false }.keyboardShortcut(.cancelAction)
                Button("永久删除账户", role: .destructive) {
                    let password = accountDeletionPassword
                    Task {
                        do {
                            try await cloudAccount.deleteAccount(password: password)
                            showingAccountDeletion = false
                            accountDeletionPassword = ""
                        } catch {
                            cloudAccount.presentError(error)
                        }
                    }
                }
                .disabled(accountDeletionPassword.isEmpty || cloudAccount.isBusy)
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(CodexTheme.background)
    }

    private var reportProblemSheet: some View {
        let report = SettingsDiagnostics.reportText(store: store, account: cloudAccount)
        return VStack(alignment: .leading, spacing: 14) {
            Text("报告问题")
                .font(.system(size: 18, weight: .semibold))
            Text("复制以下脱敏诊断信息并发送给内测负责人。诊断不包含 API Key、会话令牌、研究正文或模型推理内容。")
                .font(.system(size: 11)).foregroundStyle(CodexTheme.secondary)
            ScrollView {
                Text(report)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 210)
            .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                SettingsCopyButton(text: report, title: "复制诊断信息")
                Spacer()
                Button("完成") { showingReportProblem = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(CodexTheme.background)
    }
}

private struct SettingsRunHistorySnapshot: Codable {
    var runs: [AgentRunRecord]
}

private struct SettingsCatalogMetricsKey: EnvironmentKey {
    static let defaultValue: [String: String] = [:]
}

extension EnvironmentValues {
    var settingsCatalogMetrics: [String: String] {
        get { self[SettingsCatalogMetricsKey.self] }
        set { self[SettingsCatalogMetricsKey.self] = newValue }
    }
}

extension Notification.Name {
    static let labCrewSwitchWorkspace = Notification.Name("LabCrewSwitchWorkspace")
    static let labCrewWorkspaceWillSwitch = Notification.Name("LabCrewWorkspaceWillSwitch")
}
