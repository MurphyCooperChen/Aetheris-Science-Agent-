import SwiftUI
import AppKit
import WebKit
import Darwin

enum MissionWorkspaceTab: String, CaseIterable, Identifiable {
    case summary, files, browser, sideChat, changes, terminal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .summary: "任务摘要"
        case .files: "文件"
        case .browser: "浏览器"
        case .sideChat: "侧边对话"
        case .changes: "代码变更"
        case .terminal: "终端"
        }
    }
    var symbol: String {
        switch self {
        case .summary: "list.bullet.rectangle"
        case .files: "folder"
        case .browser: "globe"
        case .sideChat: "bubble.left.and.bubble.right"
        case .changes: "chevron.left.forwardslash.chevron.right"
        case .terminal: "terminal"
        }
    }
}

/// Trae 式右侧工具轨：竖排悬浮图标，点击展开对应面板；总开关保留。
struct MissionWorkspaceRail: View {
    @Binding var selection: MissionWorkspaceTab
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(RailButtonStyle(active: isExpanded))
            .help(isExpanded ? "收起工作区" : "展开工作区")

            ForEach(MissionWorkspaceTab.allCases) { tab in
                if tab == .changes || tab == .terminal {
                    Divider().overlay(CodexTheme.border).frame(width: 20).padding(.vertical, 2)
                }
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        if selection == tab && isExpanded {
                            isExpanded = false
                        } else {
                            selection = tab
                            isExpanded = true
                        }
                    }
                } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 13, weight: .regular))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(RailButtonStyle(active: isExpanded && selection == tab))
                .help(tab.title)
                .accessibilityLabel(tab.title)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
        .padding(.horizontal, 5)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(CodexTheme.border) }
        .frame(width: 46)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .onReceive(NotificationCenter.default.publisher(for: .researchOSShowMissionBrowser)) { _ in
            selection = .browser
            isExpanded = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .researchOSShowMissionArtifacts)) { _ in
            selection = .files
            isExpanded = true
        }
    }
}

private struct RailButtonStyle: ButtonStyle {
    let active: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active ? CodexTheme.text : CodexTheme.secondary)
            .background(active ? CodexTheme.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// 右侧面板容器：每个任务独立目录；新任务默认空白，不继承上一任务的引用/文件。
struct MissionWorkspacePanel: View {
    let mission: ResearchMission?
    let directory: URL?
    var runtime: AgentRuntime?
    var runner: MissionRunner? = nil
    var store: MissionStore? = nil
    @Binding var tab: MissionWorkspaceTab
    @Binding var sidePrompt: String
    @Binding var showingModelSettings: Bool
    var onSendSideChat: () -> Void
    var onOpenTerminal: () -> Void
    var contextPacket: AgentContextPacket? = nil
    var onOpenGraph: () -> Void = {}
    var onStop: () -> Void = {}
    var onRetry: () -> Void = {}

    @Environment(AgentStore.self) private var agentStore
    @Environment(WorkspaceStore.self) private var workspaceStore
    @State private var terminalCommand = ""
    @State private var terminalOutput = ""
    @State private var terminalRunning = false
    @State private var terminalProcess: Process?
    @State private var terminalDirectory: URL?
    @State private var standaloneBrowser = MissionBrowserController()

    private var sideConversation: AgentConversation? {
        guard let id = mission?.sideConversationID else { return nil }
        return agentStore.snapshot.conversations.first { $0.id == id }
    }

    private var sideRunState: AgentRunState? {
        runtime?.state(for: sideConversation?.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(tab.title, systemImage: tab.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodexTheme.text)
                Spacer()
                if let directory {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([directory])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.plain)
                    .help("在 Finder 中打开任务目录")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .overlay(alignment: .bottom) { Divider().overlay(CodexTheme.border) }

            switch tab {
            case .summary: summary
            case .files: files
            case .browser: browser
            case .sideChat: sideChat
            case .changes: changes
            case .terminal: terminal
            }
        }
        .background(CodexTheme.inspector.opacity(0.96))
        .onChange(of: directory) { oldDirectory, newDirectory in
            guard oldDirectory != newDirectory else { return }
            stopTerminalProcess()
            terminalCommand = ""
            terminalOutput = ""
            terminalDirectory = newDirectory
        }
        .onDisappear { stopTerminalProcess() }
    }

    private var emptyDirectory: Bool { directory == nil }

    @ViewBuilder
    private var summary: some View {
        if let mission {
            MissionProgressSections(
                mission: mission,
                runner: runner,
                store: store,
                onStop: onStop,
                onRetry: onRetry,
                onOpenGraph: onOpenGraph,
                contextPacket: contextPacket
            )
        } else {
            emptyHint("新建或选择一个任务后，这里显示阶段、执行动态与产物。")
        }
    }

    @ViewBuilder
    private var files: some View {
        if let directory {
            MissionFileBrowserView(root: directory, mission: mission, store: store)
        } else {
            emptyHint("此任务还没有文件。")
        }
    }

    private var browser: some View {
        let selectedController = runner?.browserController ?? runtime?.browserController ?? standaloneBrowser
        return MissionBrowserView(
            directory: directory,
            controller: selectedController,
            missionID: mission?.id,
            onResolveApproval: { request, approved, dangerousConfirmed in
                if runner?.browserController === selectedController {
                    runner?.resolveBrowserApproval(id: request.id, approved: approved)
                }
                NotificationCenter.default.post(
                    name: .researchOSResolveBrowserApproval,
                    object: nil,
                    userInfo: [
                        "approvalID": request.id,
                        "approved": approved,
                        "dangerousConfirmed": dangerousConfirmed
                    ]
                )
            }
        )
        .id(mission?.id ?? UUID())
    }

    private var sideChat: some View {
        VStack(spacing: 0) {
            if let conversation = sideConversation, !conversation.messages.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(conversation.messages.filter { message in
                                message.role != .tool || AgentActivityBuilder.orphanToolMessages(in: conversation.messages).contains { $0.id == message.id }
                            }) { message in
                                MissionSideMessage(
                                    message: message,
                                    showActivity: workspaceStore.settings.showAgentActivity,
                                    expandToolDetails: workspaceStore.settings.expandToolDetails,
                                    activity: message.role == .tool
                                        ? AgentTurnActivity(orphanTools: [AgentActivityBuilder.standalone(message: message)])
                                        : AgentActivityBuilder.activity(
                                            for: message,
                                            in: conversation.messages,
                                            reasoningVisible: workspaceStore.settings.showReasoning
                                        )
                                )
                                    .id(message.id)
                            }
                            if let sideRunState, sideRunState.isRunning {
                                let live = AgentActivityBuilder.liveActivity(state: sideRunState)
                                if workspaceStore.settings.showAgentActivity && !live.isEmpty {
                                    AgentTurnActivityView(
                                        activity: live,
                                        compact: true,
                                        showsDetailsByDefault: true,
                                        expandToolDetails: workspaceStore.settings.expandToolDetails
                                    )
                                }
                                if !sideRunState.streamingText.isEmpty {
                                    Text(sideRunState.streamingText)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(CodexTheme.text)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(9)
                                        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                                } else {
                                    AgentLiveActivityIndicator(
                                        title: AgentActivityBuilder.phaseTitle(state: sideRunState),
                                        compact: true
                                    )
                                }
                            }
                            Color.clear.frame(height: 1).id("side-bottom")
                        }
                        .padding(12)
                    }
                    .onChange(of: conversation.messages.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("side-bottom", anchor: .bottom) }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("侧边对话已带入当前任务摘要、证据与选中产物；在这里追问不会打断主任务执行。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CodexTheme.secondary)
                        Text("可追问术语、某条结论、文献依据或下一步实验设计。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    .padding(14)
                }
            }
            if let error = sideRunState?.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.system(size: 9))
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                ModelPickerControl(showingModelSettings: $showingModelSettings)
                HStack(spacing: 8) {
                TextField("基于当前任务追问…", text: $sidePrompt, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .lineLimit(1...4)
                    .onSubmit(onSendSideChat)
                    .disabled(sideRunState?.isRunning == true)
                if sideRunState?.isRunning == true {
                    ProgressView().controlSize(.small)
                }
                Button(action: onSendSideChat) { Image(systemName: "arrow.up.circle.fill") }
                    .buttonStyle(.plain)
                    .disabled(sidePrompt.trimmingCharacters(in: .whitespaces).isEmpty || sideRunState?.isRunning == true)
                }
            }
            .padding(10)
        }
    }

    private var changes: some View {
        Group {
            if let directory, let mission {
                MissionCodeChangesView(directory: directory, mission: mission)
            } else { emptyHint("暂无代码变更。") }
        }
    }

    private var terminal: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("任务终端").font(.system(size: 10.5, weight: .semibold))
                Spacer()
                Button("外部终端", action: onOpenTerminal)
                    .controlSize(.small)
                    .disabled(directory == nil)
            }
            if directory != nil {
                HStack(spacing: 6) {
                    Text("$").font(.system(size: 10, design: .monospaced)).foregroundStyle(CodexTheme.tertiary)
                    TextField("在任务目录运行命令（仅手动操作）", text: $terminalCommand, onCommit: runTerminalCommand)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10, design: .monospaced))
                        .disabled(terminalRunning)
                    if terminalRunning { ProgressView().controlSize(.small) }
                Button(terminalRunning ? "停止" : "运行", action: {
                    if terminalRunning { stopTerminalProcess() } else { runTerminalCommand() }
                })
                .controlSize(.small)
                .disabled(!terminalRunning && terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("mission-terminal-run")
                }
                .padding(8)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                ScrollView {
                    Text(terminalOutput.isEmpty ? "命令输出显示在这里。Agent 自动执行的代码仍经过独立沙箱；此处命令以当前用户权限运行，请只输入你信任的命令。" : terminalOutput)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                MissionFileList(directory: directory!, subdirectory: "logs", emptyText: "暂无自动运行日志。")
            } else {
                emptyHint("新建或选择任务后可使用终端。")
            }
        }
        .padding(14)
    }

    private func runTerminalCommand() {
        let command = terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, let directory, !terminalRunning else { return }
        terminalRunning = true
        terminalOutput = "$ \(command)\n"
        terminalCommand = ""
        terminalDirectory = directory
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": directory.path]
        // Put the shell in its own process group immediately after launch so
        // Stop can terminate child processes as well.
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        terminalProcess = process
        let launchedDirectory = directory
        Task.detached {
            do { try process.run() } catch {
                await MainActor.run {
                    guard terminalDirectory == launchedDirectory else { return }
                    terminalOutput += "无法启动：\(error.localizedDescription)"
                    terminalRunning = false
                    terminalProcess = nil
                }
                return
            }
            let pid = process.processIdentifier
            setpgid(pid, pid)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? "[二进制输出]"
            let status = process.terminationStatus
            await MainActor.run {
                guard terminalDirectory == launchedDirectory else { return }
                terminalOutput += output.suffix(30_000)
                terminalOutput += "\n[exit \(status)]"
                terminalRunning = false
                terminalProcess = nil
            }
        }
    }

    private func stopTerminalProcess() {
        guard let process = terminalProcess, process.isRunning else {
            terminalProcess = nil
            terminalRunning = false
            return
        }
        let pid = process.processIdentifier
        if kill(-pid, SIGTERM) != 0 { kill(pid, SIGTERM) }
        terminalOutput += "\n[已请求停止]"
        terminalRunning = false
        terminalProcess = nil
    }

    private func emptyHint(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.tertiary)
                .multilineTextAlignment(.center)
                .padding(24)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func statusColor(_ status: MissionTaskStatus) -> Color {
        switch status {
        case .succeeded, .cached: CodexTheme.green
        case .running: CodexTheme.accent
        case .waiting: CodexTheme.orange
        case .failed: .red
        default: CodexTheme.tertiary
        }
    }
}

private struct MissionBrowserView: View {
    let directory: URL?
    let controller: MissionBrowserController
    let missionID: UUID?
    var onResolveApproval: ((BrowserApprovalRequest, Bool, Bool) -> Void)? = nil
    @State private var addressDraft = ""
    @State private var addressError: String?
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            navigationBar
            if controller.isLoading {
                ProgressView(value: max(0.05, controller.loadingProgress))
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                    .frame(height: 2)
            } else {
                Divider().overlay(CodexTheme.border)
            }
            statusBar
            if let request = controller.pendingApprovals.first {
                BrowserApprovalBar(controller: controller, request: request) { approved, confirmed in
                    onResolveApproval?(request, approved, confirmed)
                }
                Divider().overlay(CodexTheme.border)
            }
            if let error = addressError ?? controller.lastError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text(error)
                        .font(.system(size: 9))
                        .lineLimit(3)
                    Spacer()
                    if addressError != nil {
                        Button { addressError = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                    }
                }
                .foregroundStyle(CodexTheme.orange)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(CodexTheme.orange.opacity(0.08))
                Divider().overlay(CodexTheme.border)
            }
            MissionWebView(controller: controller)
        }
        .onAppear {
            controller.configureMission(id: missionID, directory: directory)
            addressDraft = controller.addressText
        }
        .onChange(of: directory) { _, newValue in
            controller.updateTaskDirectory(newValue)
        }
        .onChange(of: controller.addressText) { _, newValue in
            guard !addressFocused else { return }
            addressDraft = newValue
        }
        .onChange(of: controller.currentURL) { _, newValue in
            guard !addressFocused, let newValue, !newValue.isFileURL else { return }
            addressDraft = newValue.absoluteString
        }
    }

    private var navigationBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Button { controller.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!controller.canGoBack)
                    .help("后退")
                Button { controller.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!controller.canGoForward)
                    .help("前进")
                Button { controller.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新")
                Button {
                    if controller.researchIndexURL != nil {
                        controller.openResearchSite()
                    } else {
                        try? controller.navigate(to: BrowserURLPolicy.defaultHomepage.absoluteString)
                    }
                } label: { Image(systemName: "house") }
                    .help(controller.researchIndexURL == nil ? "打开知网首页" : "打开研究网站")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(CodexTheme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(CodexTheme.tertiary)
                TextField("输入网址或搜索主机名", text: $addressDraft, onCommit: submitAddress)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10, design: .monospaced))
                    .focused($addressFocused)
                    .accessibilityLabel("浏览器地址栏")
                Button { submitAddress() } label: { Image(systemName: "arrow.right.circle.fill") }
                    .buttonStyle(.plain)
                    .help("打开地址")
                Button { controller.openInSystemBrowser() } label: { Image(systemName: "safari") }
                    .buttonStyle(.plain)
                    .help("在系统浏览器打开当前网页")
                    .disabled(controller.currentURL == nil)
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }

            if controller.researchIndexURL != nil {
                Button("研究网站") { controller.openResearchSite() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
    }

    private var statusBar: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(controller.isLoading ? CodexTheme.accent : CodexTheme.green)
                .frame(width: 5, height: 5)
            Text(controller.isLoading ? "正在加载…" : (controller.domain.isEmpty ? "任务浏览器" : controller.domain))
                .font(.system(size: 8.5))
                .foregroundStyle(CodexTheme.tertiary)
                .lineLimit(1)
            Spacer()
            Text("登录/验证码由你手动完成")
                .font(.system(size: 8))
                .foregroundStyle(CodexTheme.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 21)
    }

    private func submitAddress() {
        do {
            let url = try BrowserURLPolicy.normalize(addressDraft, taskDirectory: directory)
            addressError = nil
            addressDraft = url.isFileURL ? url.path : url.absoluteString
            try controller.navigate(to: url.absoluteString)
        } catch {
            addressError = error.localizedDescription
        }
    }
}

private struct BrowserApprovalBar: View {
    let controller: MissionBrowserController
    let request: BrowserApprovalRequest
    var onResolve: ((Bool, Bool) -> Void)? = nil
    @State private var dangerousConfirmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(request.title, systemImage: "network")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(CodexTheme.orange)
            Text(request.summary)
                .font(.system(size: 9.5))
                .foregroundStyle(CodexTheme.secondary)
                .lineLimit(5)
            if let destination = request.destination {
                Text("目标：\(destination)")
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                    .lineLimit(2)
            }
            if request.requiresDangerousConfirmation {
                Toggle("我已核对将输入/提交的网页文本及目标，确认可能外发研究内容。", isOn: $dangerousConfirmed)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.orange)
                    .disabled(controller.resolvingApprovalIDs.contains(request.id))
            }
            HStack {
                if controller.resolvingApprovalIDs.contains(request.id) {
                    ProgressView().controlSize(.mini)
                    Text("正在处理…").font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                }
                Spacer()
                Button("拒绝") { resolve(false) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(controller.resolvingApprovalIDs.contains(request.id))
                Button("允许一次") { resolve(true) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(controller.resolvingApprovalIDs.contains(request.id) || (request.requiresDangerousConfirmation && !dangerousConfirmed))
            }
        }
        .padding(9)
        .background(CodexTheme.orange.opacity(0.07))
    }

    private func resolve(_ approved: Bool) {
        if let onResolve {
            onResolve(approved, dangerousConfirmed)
            return
        }
        NotificationCenter.default.post(
            name: .researchOSResolveBrowserApproval,
            object: nil,
            userInfo: [
                "approvalID": request.id,
                "approved": approved,
                "dangerousConfirmed": dangerousConfirmed
            ]
        )
    }
}

private struct MissionWebView: NSViewRepresentable {
    let controller: MissionBrowserController

    final class Coordinator {
        weak var controller: MissionBrowserController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.controller = controller
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsBackForwardNavigationGestures = true
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.controller = controller
        controller.attach(nsView)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.controller?.detach(nsView)
        nsView.stopLoading(nil)
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }
}

private struct MissionSideMessage: View {
    let message: AgentMessage
    var showActivity = true
    var expandToolDetails = false
    var activity = AgentTurnActivity()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(message.role == .user ? "我" : "Aetheris")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(message.role == .user ? CodexTheme.accent : CodexTheme.tertiary)
            if !activity.isEmpty && showActivity {
                AgentTurnActivityView(activity: activity, compact: true, expandToolDetails: expandToolDetails)
            }
            if !message.content.isEmpty {
                Text(message.content)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(9)
        .background(
            message.role == .user ? CodexTheme.accent.opacity(0.09) : CodexTheme.subtleFill,
            in: RoundedRectangle(cornerRadius: 8)
        )
    }
}

private struct MissionFileTree: View {
    let root: URL
    @State private var entries: [URL] = []

    var body: some View {
        List(entries, id: \.self) { url in
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Label(url.lastPathComponent, systemImage: url.hasDirectoryPath ? "folder" : "doc.text")
                    .font(.system(size: 10.5))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        .listStyle(.sidebar)
        .onAppear(perform: reload)
    }

    private func reload() {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)
        entries = (items ?? []).sorted { lhs, rhs in
            let leftDir = (try? lhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let rightDir = (try? rhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return leftDir == rightDir ? lhs.lastPathComponent < rhs.lastPathComponent : leftDir
        }
    }
}

struct MissionCodeChangeRecord: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let diff: String
}

enum MissionCodeChangesLoader {
    static func load(directory: URL, conversations: [AgentConversation], mission: ResearchMission) -> [MissionCodeChangeRecord] {
        var records: [MissionCodeChangeRecord] = []
        let conversationIDs = Set([mission.conversationID, mission.sideConversationID].compactMap { $0 })
        for conversation in conversations where conversationIDs.contains(conversation.id) {
            for message in conversation.messages {
                for call in message.toolCalls {
                    for change in call.fileChanges where !change.unifiedDiff.isEmpty {
                        records.append(MissionCodeChangeRecord(
                            id: "agent:\(call.id):\(change.id)",
                            title: "\(change.operation.title) · \(change.relativePath)",
                            detail: call.name,
                            diff: change.unifiedDiff
                        ))
                    }
                }
            }
        }
        let changesDirectory = directory.appendingPathComponent("changes", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: changesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in urls where ["diff", "patch"].contains(url.pathExtension.lowercased()) {
            guard let safeURL = MissionArtifactLibrary.secureURL(
                relativePath: "changes/\(url.lastPathComponent)",
                directory: directory
            ),
            let values = try? safeURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true,
                  let data = try? Data(contentsOf: safeURL, options: [.mappedIfSafe]),
                  data.count <= 2_000_000,
                  let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            records.append(MissionCodeChangeRecord(
                id: "file:\(url.lastPathComponent)",
                title: url.lastPathComponent,
                detail: "任务变更记录",
                diff: text
            ))
        }
        var seen = Set<String>()
        return records.filter { seen.insert($0.id).inserted }
    }
}

struct MissionCodeChangesView: View {
    let directory: URL
    let mission: ResearchMission
    @Environment(AgentStore.self) private var agentStore
    @State private var records: [MissionCodeChangeRecord] = []
    @State private var selectedRecordID: String?

    private var selected: MissionCodeChangeRecord? {
        records.first { $0.id == selectedRecordID } ?? records.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("代码变更", systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer()
                Button("刷新") { reload() }.controlSize(.small)
            }
            .padding(12)
            Divider().overlay(CodexTheme.border)

            if records.isEmpty {
                ScrollView {
                    Text("还没有已记录的代码变更。已审批的文件修改和 changes/*.diff、*.patch 会显示在这里；当前 code/ 中的普通脚本不等于一次差异对比。")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.tertiary)
                        .padding(16)
                    MissionFileList(directory: directory, subdirectory: "code", emptyText: "还没有生成代码。")
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(records) { record in
                            Button(record.title) { selectedRecordID = record.id }
                                .buttonStyle(.plain)
                                .font(.system(size: 9, design: .monospaced))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .frame(height: 25)
                                .background(selected?.id == record.id ? CodexTheme.selected : CodexTheme.faintFill, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                if let selected {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(selected.title).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        Text(selected.detail).font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    ScrollView([.vertical, .horizontal]) {
                        Text(selected.diff)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(CodexTheme.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(12)
                    }
                    .background(Color.black.opacity(0.05))
                }
                Divider().overlay(CodexTheme.border)
                Text("代码文件").font(.system(size: 9, weight: .semibold)).foregroundStyle(CodexTheme.tertiary).padding(.horizontal, 12).padding(.top, 8)
                MissionFileList(directory: directory, subdirectory: "code", emptyText: "没有额外代码文件。")
            }
        }
        .onAppear { reload() }
        .onChange(of: directory) { _, _ in reload() }
    }

    private func reload() {
        records = MissionCodeChangesLoader.load(
            directory: directory,
            conversations: agentStore.snapshot.conversations,
            mission: mission
        )
        if !records.contains(where: { $0.id == selectedRecordID }) {
            selectedRecordID = records.first?.id
        }
    }
}

private struct MissionFileList: View {
    let directory: URL
    let subdirectory: String
    let emptyText: String
    @State private var files: [URL] = []

    var body: some View {
        Group {
            if files.isEmpty {
                Text(emptyText).font(.system(size: 10)).foregroundStyle(CodexTheme.tertiary).padding(14)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(files, id: \.self) { url in
                            Button { NSWorkspace.shared.open(url) } label: {
                                Label(url.lastPathComponent, systemImage: "doc.text")
                                    .font(.system(size: 10.5)).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .onAppear {
            let dir = directory.appendingPathComponent(subdirectory, isDirectory: true)
            files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        }
    }
}
