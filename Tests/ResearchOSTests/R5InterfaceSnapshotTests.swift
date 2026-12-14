import XCTest
import SwiftUI
import AppKit
@testable import ResearchOS

@MainActor
final class R5InterfaceSnapshotTests: XCTestCase {
    func testGenerateR5Snapshots() throws {
        guard ProcessInfo.processInfo.environment["RESEARCHOS_UI_SNAPSHOT"] == "1" else {
            throw XCTSkip("仅在显式要求生成 R5 界面快照时运行")
        }
        let output = URL(fileURLWithPath: "/tmp/researchos-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("R5Snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agent = AgentStore(storageDirectory: directory)
        let manager = WorkspaceManager(applicationSupportDirectory: directory, legacySupportDirectory: directory)
        let project = try XCTUnwrap(store.projects.first)
        store.settings.appearance = .dark
        CodexTheme.update(settings: store.settings)
        let update = AppUpdateManager()
        for section in AetherisSettingsSection.allCases {
            let view = AetherisSettingsView(
                section: section,
                selectedProjectID: project.id,
                updateManager: update
            )
            .environment(store)
            .environment(agent)
            .environment(manager)
            .frame(width: 1240, height: 800)
            .preferredColorScheme(.dark)
            try render(view, name: "r5-settings-\(section.rawValue)", output: output)
        }

        for (section, appearance, size, suffix) in [
            (AetherisSettingsSection.general, AppearanceMode.light, CGSize(width: 1100, height: 700), "general-light-1100"),
            (.profile, AppearanceMode.light, CGSize(width: 1240, height: 800), "profile-light"),
            (.needsMe, AppearanceMode.light, CGSize(width: 1100, height: 700), "needsMe-light-1100"),
            (.network, AppearanceMode.dark, CGSize(width: 1100, height: 700), "network-dark-1100"),
        ] {
            store.settings.appearance = appearance
            CodexTheme.update(settings: store.settings)
            let view = AetherisSettingsView(
                section: section,
                selectedProjectID: project.id,
                updateManager: update
            )
            .environment(store)
            .environment(agent)
            .environment(manager)
            .frame(width: size.width, height: size.height)
            .preferredColorScheme(appearance.colorScheme)
            try render(view, name: "r5-settings-\(suffix)", output: output)
        }

        var assistant = AgentMessage(role: .assistant, content: "已完成检索与分析，结论如下。")
        assistant.reasoningContent = "这是用于快照的真实推理内容示例；只有提供商返回时才展示。"
        assistant.toolCalls = [
            AgentToolCall(
                id: "snapshot-search",
                name: "search_literature",
                argumentsJSON: #"{"query":"aspirin green synthesis"}"#,
                result: "返回 3 条公开题录。",
                status: .completed
            ),
            AgentToolCall(
                id: "snapshot-analysis",
                name: "analyze_dataset",
                argumentsJSON: #"{"dataset_id":"dataset"}"#,
                result: "执行失败：缺少数值列。",
                status: .failed
            )
        ]
        let messages = [
            AgentMessage(role: .user, content: "分析这些资料"),
            assistant,
            AgentMessage(role: .tool, content: "返回 3 条公开题录。", toolCallID: "snapshot-search", toolName: "search_literature"),
            AgentMessage(role: .tool, content: "执行失败：缺少数值列。", toolCallID: "snapshot-analysis", toolName: "analyze_dataset")
        ]
        let activity = AgentActivityBuilder.activity(for: assistant, in: messages)
        try render(
            AgentTurnActivityView(activity: activity, expandToolDetails: true)
                .padding(20)
                .frame(width: 780)
                .background(CodexTheme.background)
                .preferredColorScheme(.dark),
            name: "r5-agent-activity",
            output: output
        )

        let artifacts = (0..<18).map { index in
            let category: MissionArtifactCategory = index < 2 ? .reportDocument : (index < 8 ? .evidenceData : .codeArchive)
            return MissionArtifact(
                name: index == 0 ? "研究报告 PDF" : "产物 \(index)",
                relativePath: index == 0 ? "report/report.pdf" : "logs/file-\(index).jsonl",
                kind: index == 0 ? "pdf" : "jsonl",
                size: 12_000 + index * 1_000,
                isPrimary: index == 0,
                category: category
            )
        }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("report"), withIntermediateDirectories: true)
        try Data("%PDF-1.4 fixture".utf8).write(to: directory.appendingPathComponent("report/report.pdf"))
        try render(
            MissionArtifactTurnSection(artifacts: artifacts, directory: directory)
                .padding(20)
                .frame(width: 780)
                .background(CodexTheme.background)
                .preferredColorScheme(.dark),
            name: "r5-artifacts",
            output: output
        )

        let markdown = "# 研究资料\n\n这是用于检查排版的 Markdown 预览。\n\n| 方法 | 样本数 |\n| --- | ---: |\n| A | 12 |\n| B | 18 |\n"
        let markdownURL = directory.appendingPathComponent("preview.md")
        try markdown.write(to: markdownURL, atomically: true, encoding: .utf8)
        try render(
            DocumentPreviewView(url: markdownURL, allowedRoot: directory)
                .frame(width: 900, height: 620)
                .background(CodexTheme.background)
                .preferredColorScheme(.dark),
            name: "r5-document-preview",
            output: output
        )
    }

    func testGenerateMissionWorkspaceSnapshots() throws {
        guard ProcessInfo.processInfo.environment["RESEARCHOS_UI_SNAPSHOT"] == "1" else {
            throw XCTSkip("仅在显式要求生成 R5 界面快照时运行")
        }
        let fixture = URL(fileURLWithPath: "/tmp/aetheris-mission-walkthrough.4Qwi3Q/Missions/6752E689-6DDC-4B0E-A85D-A96E813B60B1", isDirectory: true)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: fixture.path), "缺少 Mission 六栏隔离 fixture")
        let output = URL(fileURLWithPath: "/tmp/researchos-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let store = WorkspaceStore(storageDirectory: fixture.deletingLastPathComponent().deletingLastPathComponent())
        let agent = AgentStore(storageDirectory: fixture.deletingLastPathComponent().deletingLastPathComponent())
        let mission = try XCTUnwrap(MissionStore(storageDirectory: fixture.deletingLastPathComponent().deletingLastPathComponent()).missions.first)
        CodexTheme.update(settings: store.settings)

        try render(
            MissionProgressSections(
                mission: mission,
                runner: nil,
                store: nil,
                onStop: {},
                onRetry: {},
                onOpenGraph: {},
                contextPacket: nil
            )
            .environment(agent)
            .frame(width: 390, height: 720)
            .background(CodexTheme.inspector)
            .preferredColorScheme(.light),
            name: "r5-mission-summary-fixed",
            output: output
        )

        let changes = MissionCodeChangesView(directory: fixture, mission: mission)
            .environment(agent)
            .frame(width: 390, height: 720)
            .background(CodexTheme.inspector)
            .preferredColorScheme(.light)
        try render(changes, name: "r5-mission-changes-diff", output: output)
    }

    func testGenerateDocumentFormatSnapshots() throws {
        guard ProcessInfo.processInfo.environment["RESEARCHOS_UI_SNAPSHOT"] == "1" else {
            throw XCTSkip("仅在显式要求生成 R5 界面快照时运行")
        }
        let root = URL(fileURLWithPath: "/tmp/aetheris-r5-fixtures", isDirectory: true)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: root.path), "缺少合成预览 fixtures")
        let output = URL(fileURLWithPath: "/tmp/researchos-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let names = [
            "table.csv", "notes.md", "evidence.json", "chart.png", "report.html",
            "sample.docx", "sample.xlsx", "sample.pptx", "unsupported.bin"
        ]
        for name in names {
            let url = root.appendingPathComponent(name)
            let settle: TimeInterval = ["report.html", "sample.docx", "sample.xlsx", "sample.pptx"].contains(name) ? 0.8 : 0.1
            try render(
                DocumentPreviewView(url: url, allowedRoot: root)
                    .frame(width: 1000, height: 680)
                    .background(CodexTheme.background)
                    .preferredColorScheme(.dark),
                name: "r5-preview-\(url.deletingPathExtension().lastPathComponent)-\(url.pathExtension)",
                output: output,
                settle: settle
            )
        }
        let aspirin = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/task11-aspirin/report/report.pdf")
        if FileManager.default.fileExists(atPath: aspirin.path) {
            try render(
                DocumentPreviewView(url: aspirin, allowedRoot: aspirin.deletingLastPathComponent())
                    .frame(width: 1000, height: 680)
                    .background(CodexTheme.background)
                    .preferredColorScheme(.dark),
                name: "r5-preview-report-pdf",
                output: output,
                settle: 0.5
            )
        }
    }

    private func render<V: View>(_ view: V, name: String, output: URL, settle: TimeInterval = 0.08) throws {
        // ImageRenderer can evaluate SwiftUI actions without an AppKit update
        // cycle and traps for environment-rich settings views. Host the view
        // in a real offscreen window, force layout/display, then capture it.
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let width = max(1, size.width)
        let height = max(1, size.height)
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
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            window.orderOut(nil)
            throw NSError(domain: "R5Snapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法创建 \(name) 位图"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            window.orderOut(nil)
            throw NSError(domain: "R5Snapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法编码 \(name)"])
        }
        window.orderOut(nil)
        let url = output.appendingPathComponent("\(name).png")
        try data.write(to: url)
        print("R5_SNAPSHOT=\(url.path) size=\(Int(width))x\(Int(height))")
    }
}
