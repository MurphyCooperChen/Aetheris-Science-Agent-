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
        let directory = temporaryDirectory()
        defer { remove(directory) }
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
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "Snapshot", code: 1)
        }
        let url = URL(fileURLWithPath: "/tmp/researchos-verify/\(name).png")
        try data.write(to: url)
        print("UI_SNAPSHOT=\(url.path)")
    }
}
