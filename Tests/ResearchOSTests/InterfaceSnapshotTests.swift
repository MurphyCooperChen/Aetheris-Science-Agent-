import XCTest
import SwiftUI
import AppKit
@testable import ResearchOS

@MainActor
final class InterfaceSnapshotTests: XCTestCase {
    func testReviewSnapshots() throws {
        guard ProcessInfo.processInfo.environment["RESEARCHOS_UI_SNAPSHOT"] == "1" else {
            throw XCTSkip("仅在显式要求生成界面快照时运行")
        }
        let directory: URL
        if let preserved = ProcessInfo.processInfo.environment["RESEARCHOS_UI_FIXTURE_DIR"], !preserved.isEmpty {
            directory = URL(fileURLWithPath: preserved, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } else {
            directory = temporaryDirectory()
            defer { remove(directory) }
        }
        let store = WorkspaceStore(storageDirectory: directory)
        let agent = AgentStore(storageDirectory: directory)
        let workflows = WorkflowStore(storageDirectory: directory)
        let runHistory = AgentRunHistoryStore(storageDirectory: directory)
        let manager = WorkspaceManager(applicationSupportDirectory: directory, legacySupportDirectory: directory)
        let project = try XCTUnwrap(store.projects.first)
        let conversation = try XCTUnwrap(agent.createConversation(projectID: project.id, title: "钙钛矿文献比较"))
        agent.snapshot.selectedConversationID = conversation.id
        _ = try XCTUnwrap(workflows.createWorkflow(name: "文献证据综述", projectID: project.id))
        store.settings.workspaceName = "催化材料课题"

        // Bind a Mission to the selected conversation so the snapshot covers
        // the right-side workspace: top-bar continuity and tool-rail placement.
        let missions = MissionStore(storageDirectory: directory)
        var mission = ResearchMission(question: "UI 走查 · 右侧工作区布局", projectID: project.id)
        mission.conversationID = conversation.id
        mission.status = .succeeded
        missions.upsert(mission)

        let root = directory.appendingPathComponent("CapturedWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try manager.open(url: root)

        for appearance in [AppearanceMode.dark, .light] {
            store.settings.appearance = appearance
            let suffix = appearance == .dark ? "dark" : "light"

            let workspace = CodexWorkspaceView()
                .environment(store)
                .environment(agent)
                .environment(workflows)
                .environment(runHistory)
                .environment(manager)
                .environment(WindowManager())
                .environment(\.labCrewFontSize, 12)
                .frame(width: 1440, height: 900)
                .preferredColorScheme(appearance.colorScheme)
            try render(workspace, name: "workspace-\(suffix)")

            let settings = AetherisSettingsView(section: .general, selectedProjectID: project.id)
                .environment(store)
                .environment(agent)
                .environment(manager)
                .frame(width: 1040, height: 680)
                .preferredColorScheme(appearance.colorScheme)
            try render(settings, name: "settings-\(suffix)")

            let request = ResourceNameRequest(kind: .conversation, projectID: project.id, onCommit: { _, _, _ in })
            let naming = ResourceNameSheet(request: request, projects: store.projects, onCreate: { _ in }, onCancel: {})
                .preferredColorScheme(appearance.colorScheme)
            try render(naming, name: "naming-\(suffix)")
        }

        let approval = PendingApproval(
            conversationID: conversation.id,
            toolCallID: "call-review",
            title: "允许写入研究笔记？",
            summary: "将新建《方法对照》并追加到项目笔记，不会覆盖已有内容。",
            note: ProposedNote(title: "方法对照", content: "保留原始数据与页码引用。", projectID: project.id)
        )
        let card = CodexApprovalCard(
            approval: approval,
            toolName: "propose_research_note",
            projectName: project.name,
            targetPath: "workspace.json · 项目笔记",
            isResolving: false,
            resolvingDecision: nil,
            respond: { _ in },
            respondWithDangerConfirmation: { _, _ in }
        )
        .padding(20)
        .background(CodexTheme.background)
        .preferredColorScheme(.dark)
        try render(card, name: "approval-dark")
    }

    private func render<V: View>(_ view: V, name: String) throws {
        // ImageRenderer can report a fitting width smaller than the explicit
        // window frame for environment-rich workspaces. Host in a real
        // offscreen AppKit window so geometry and appearance match the app.
        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        let width = max(1, fitting.width)
        let height = max(1, fitting.height)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.alphaValue = 1
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        // Let panel/padding transitions finish; capturing mid-animation
        // produces ghosted double exposures of the top bar and composer.
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            window.orderOut(nil)
            throw NSError(domain: "Snapshot", code: 1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            window.orderOut(nil)
            throw NSError(domain: "Snapshot", code: 1)
        }
        window.orderOut(nil)
        let url = URL(fileURLWithPath: "/tmp/researchos-verify/\(name).png")
        try data.write(to: url)
        print("UI_SNAPSHOT=\(url.path) size=\(Int(width))x\(Int(height))")
    }
}
