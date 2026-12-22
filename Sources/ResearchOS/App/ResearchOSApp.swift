import SwiftUI
import AppKit

extension Notification.Name {
    static let researchOSShowModelSettings = Notification.Name("ResearchOSShowModelSettings")
    static let researchOSNewConversation = Notification.Name("ResearchOSNewConversation")
    static let labCrewShowSettings = Notification.Name("LabCrewShowSettings")
    static let labCrewCloseSettings = Notification.Name("LabCrewCloseSettings")
    static let labCrewNewTask = Notification.Name("LabCrewNewTask")
    static let labCrewModelSettingsDidFinish = Notification.Name("LabCrewModelSettingsDidFinish")
    static let researchOSToggleSidebar = Notification.Name("ResearchOSToggleSidebar")
}

@main
struct ResearchOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var workspaceManager: WorkspaceManager
    @State private var session: WorkspaceSession?
    @State private var windows = WindowManager()
    @State private var didAttemptWorkspaceRestore = false

    init() {
        if AgentMCPStdio.runIfRequested() {
            // runIfRequested 在 stdio 结束后退出；此分支仅防止继续构建 UI。
        }
        _workspaceManager = State(initialValue: WorkspaceManager())
    }

    var body: some Scene {
        WindowGroup("Aetheris") {
            Group {
                if let session {
                    CodexWorkspaceView(onSwitchWorkspace: { url in
                        openWorkspace(url)
                    })
                        .id(session.generation)
                        .environment(session.store)
                        .environment(session.agentStore)
                        .environment(session.runHistory)
                        .environment(session.workflowStore)
                        .environment(workspaceManager)
                        .environment(windows)
                } else {
                    WorkspaceWelcomeView(manager: workspaceManager) { url in
                        openWorkspace(url)
                    }
                    .preferredColorScheme(nil)
                }
            }
            .frame(minWidth: 1100, minHeight: 700)
            .onAppear {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                NSApp.presentationOptions = []
                configureWindow()
                if session == nil && !didAttemptWorkspaceRestore {
                    didAttemptWorkspaceRestore = true
                    if let url = workspaceManager.restoreFromEnvironment() {
                        openWorkspace(url)
                    }
                }
            }
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 Aetheris") { AppActions.showAbout() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    NotificationCenter.default.post(name: .labCrewShowSettings, object: AetherisSettingsSection.general)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button("新建研究任务…") {
                    NotificationCenter.default.post(name: .labCrewNewTask, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                Button("导入资料…") {
                    if let session { AppActions.openFile(store: session.store, windows: windows) }
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存工作区") {
                    session?.store.save()
                    session?.agentStore.save()
                    session?.workflowStore.save()
                }
                .keyboardShortcut("s", modifiers: .command)
            }
            CommandGroup(after: .saveItem) {
                Button("全局搜索…") {
                    NotificationCenter.default.post(name: .researchOSShowGlobalSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                .help("搜索对话、任务、论文、工作流、产物和文件")
                Button("隐藏或显示侧栏") {
                    NotificationCenter.default.post(name: .researchOSToggleSidebar, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
            }
            CommandGroup(replacing: .help) {
                Button("Aetheris 使用帮助") {
                    NotificationCenter.default.post(
                        name: .labCrewShowSettings,
                        object: AetherisSettingsSection.shortcuts
                    )
                }
                .keyboardShortcut("?", modifiers: [.command, .shift])
            }
        }
    }

    private func openWorkspace(_ url: URL) {
        let previousSession = session
        previousSession?.store.save()
        previousSession?.agentStore.save()
        previousSession?.workflowStore.save()
        do {
            let root = try workspaceManager.open(url: url)
            let nextSession = WorkspaceSession(root: root)
            previousSession?.suspendWrites()
            session = nextSession
            configureWindow()
        } catch {
            workspaceManager.lastError = error.localizedDescription
        }
    }

    private func configureWindow() {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil }) else { return }
        window.title = "Aetheris"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.minSize = NSSize(width: 1100, height: 700)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(1440, visible.width - 40)
        let height = min(900, visible.height - 40)
        window.setContentSize(NSSize(width: width, height: height))
        window.center()
    }
}

@MainActor
@Observable
final class WorkspaceSession {
    let rootURL: URL
    let store: WorkspaceStore
    let agentStore: AgentStore
    let runHistory: AgentRunHistoryStore
    let workflowStore: WorkflowStore
    let generation = UUID()
    let writeGate = WorkspaceWriteGate()

    init(root: URL) {
        rootURL = root
        store = WorkspaceStore(storageDirectory: root)
        agentStore = AgentStore(storageDirectory: root)
        runHistory = AgentRunHistoryStore(storageDirectory: root)
        workflowStore = WorkflowStore(storageDirectory: root)
        store.writeGate = writeGate
        agentStore.writeGate = writeGate
        runHistory.writeGate = writeGate
        workflowStore.writeGate = writeGate
    }

    func suspendWrites() {
        writeGate.suspend()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static func revealSystemChrome() {
        NSApp.presentationOptions = []
    }

    static func restoreImmersiveChrome() {
        NSApp.presentationOptions = []
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.contentView != nil {
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }
}
