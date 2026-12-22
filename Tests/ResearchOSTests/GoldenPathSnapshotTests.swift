import XCTest
import SwiftUI
import AppKit
@testable import ResearchOS

/// AC-12 证据：五条黄金路径在 1100×700 下的界面快照，外加空态与错误态。
/// 仅在 `RESEARCHOS_UI_SNAPSHOT=1` 时生成，输出到 /tmp/researchos-verify/。
@MainActor
final class GoldenPathSnapshotTests: XCTestCase {
    func testGenerateGoldenPathSnapshots() throws {
        guard ProcessInfo.processInfo.environment["RESEARCHOS_UI_SNAPSHOT"] == "1" else {
            throw XCTSkip("仅在显式要求生成黄金路径快照时运行")
        }
        let output = URL(fileURLWithPath: "/tmp/researchos-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoldenPath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agent = AgentStore(storageDirectory: directory)
        let workflows = WorkflowStore(storageDirectory: directory)
        let runHistory = AgentRunHistoryStore(storageDirectory: directory)
        let manager = WorkspaceManager(applicationSupportDirectory: directory, legacySupportDirectory: directory)
        let project = try XCTUnwrap(store.projects.first)
        store.settings.appearance = .dark
        CodexTheme.update(settings: store.settings)
        let frame = CGSize(width: 1100, height: 700)

        // 黄金路径①：首启 → 选工作区 → 发首条消息（欢迎页与空对话）。
        let conversation = try XCTUnwrap(agent.createConversation(projectID: project.id, title: "钙钛矿文献比较"))
        agent.snapshot.selectedConversationID = conversation.id
        try render(
            CodexWorkspaceView()
                .environment(store)
                .environment(agent)
                .environment(workflows)
                .environment(runHistory)
                .environment(manager)
                .environment(WindowManager())
                .environment(\.labCrewFontSize, 12)
                .frame(width: frame.width, height: frame.height)
                .preferredColorScheme(.dark),
            name: "golden1-first-run-workspace",
            output: output
        )

        // 黄金路径②：科研任务 → 步骤流 → 产物卡（完成态与失败态）。
        let missionStore = MissionStore(storageDirectory: directory)
        var mission = ResearchMission(question: "检索 Transformer 逆合成代表性工作")
        var done = MissionTask(title: "检索", kind: .literatureSearch, instruction: "检索文献")
        done.status = .succeeded
        var running = MissionTask(title: "分析", kind: .dataAnalysis, instruction: "统计结果")
        running.status = .running
        mission.tasks = [done, running]
        let reportDir = directory.appendingPathComponent("report", isDirectory: true)
        try FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true)
        try Data("%PDF-1.4 fixture".utf8).write(to: reportDir.appendingPathComponent("report.pdf"))
        mission.artifacts = [
            MissionArtifact(
                name: "研究报告 PDF",
                relativePath: "report/report.pdf",
                kind: "pdf",
                size: 24_000,
                isPrimary: true,
                category: .reportDocument
            ),
            MissionArtifact(
                name: "检索日志",
                relativePath: "logs/search.jsonl",
                kind: "jsonl",
                size: 4_200,
                category: .audit
            ),
        ]
        try render(
            MissionProgressSections(
                mission: mission,
                runner: nil,
                store: missionStore,
                onStop: {},
                onRetry: {},
                onOpenGraph: {},
                contextPacket: nil
            )
            .environment(agent)
            .frame(width: 390, height: frame.height)
            .background(CodexTheme.inspector)
            .preferredColorScheme(.dark),
            name: "golden2-mission-steps",
            output: output
        )
        try render(
            MissionArtifactTurnSection(
                artifacts: mission.artifacts,
                directory: directory,
                missionStatus: .succeeded
            )
            .frame(width: 780)
            .background(CodexTheme.background)
            .preferredColorScheme(.dark),
            name: "golden2-artifact-cards",
            output: output
        )
        // 错误态：失败任务不显示“全部完成”，零产物显示真实空态。
        try render(
            MissionArtifactTurnSection(
                artifacts: [],
                directory: directory,
                missionStatus: .failed
            )
            .frame(width: 780)
            .background(CodexTheme.background)
            .preferredColorScheme(.dark),
            name: "golden2-empty-error-state",
            output: output
        )

        // 黄金路径③：任务中点停止 → 影响面板 → 保留内容并停止。
        let impact = InterruptImpact.from(mission: mission, canResume: false)
        try render(
            InterruptSheet(
                title: "停止「检索 Transformer 逆合成代表性工作」？",
                impact: impact,
                onCancel: {},
                onStop: {},
                onResume: nil
            )
            .background(CodexTheme.background)
            .preferredColorScheme(.dark),
            name: "golden3-interrupt-impact",
            output: output
        )

        // 黄金路径④：侧栏 → 预览文件 → 关闭（文件浏览器与预览）。
        let markdown = "# 研究资料\n\n| 方法 | 样本数 |\n| --- | ---: |\n| A | 12 |\n"
        let markdownURL = directory.appendingPathComponent("notes.md")
        try markdown.write(to: markdownURL, atomically: true, encoding: .utf8)
        try render(
            WorkspaceFileBrowserView(
                papers: [],
                datasets: [],
                artifacts: [
                    WorkspaceFileItem(
                        id: "artifact:1",
                        title: "研究笔记",
                        subtitle: "notes.md · 1.2 KB",
                        url: markdownURL,
                        allowedRoot: directory,
                        category: .artifact,
                        projectName: project.name
                    ),
                    WorkspaceFileItem(
                        id: "artifact:2",
                        title: "缺失的报告",
                        subtitle: "report/lost.pdf · 已删除",
                        url: directory.appendingPathComponent("report/lost.pdf"),
                        allowedRoot: directory,
                        category: .artifact
                    ),
                ],
                projectName: { _ in project.name },
                paperURL: { _ in nil },
                datasetURL: { _ in directory.appendingPathComponent("data.csv") }
            )
            .frame(width: frame.width, height: frame.height)
            .background(CodexTheme.background)
            .preferredColorScheme(.dark),
            name: "golden4-file-browser",
            output: output
        )
        try render(
            DocumentPreviewView(url: markdownURL, allowedRoot: directory)
                .frame(width: 900, height: 620)
                .background(CodexTheme.background)
                .preferredColorScheme(.dark),
            name: "golden4-document-preview",
            output: output,
            settle: 0.2
        )

        // 黄金路径⑤：论文 → 质量门 → 稿件正文 → 投稿包。
        let paperStore = PaperStore(storageDirectory: directory)
        let paper = try XCTUnwrap(paperStore.create(title: "钙钛矿稳定性综述", researchType: .review, field: "材料"))
        try render(
            PaperWorkspaceView(store: paperStore, paperID: paper.id)
                .frame(width: frame.width, height: frame.height)
                .background(CodexTheme.background)
                .preferredColorScheme(.dark),
            name: "golden5-paper-gates-manuscript",
            output: output
        )

        // 行级 diff：审批卡/代码变更面板使用的统一渲染。
        let sampleDiff = """
        --- a/report/analysis.py
        +++ b/report/analysis.py
        @@ -12,7 +12,9 @@
         def load(path):
        -    return open(path).read()
        +    with open(path) as handle:
        +        return handle.read()
         def run():
        -    pass
        +    return load("data.csv")
        """
        try render(
            UnifiedDiffView(diff: sampleDiff)
                .frame(width: 720, height: 260)
                .background(CodexTheme.background)
                .preferredColorScheme(.dark),
            name: "golden6-line-diff",
            output: output
        )

        // 空态：全局搜索无输入/无结果。
        try render(
            GlobalSearchView(
                results: [],
                query: "",
                onQueryChange: { _ in },
                onSelect: { _ in },
                onCancel: {}
            )
            .frame(width: 640, height: 420)
            .background(CodexTheme.background)
            .preferredColorScheme(.dark),
            name: "empty-global-search",
            output: output
        )
        try render(
            GlobalSearchView(
                results: [],
                query: "zzz不存在的关键词",
                onQueryChange: { _ in },
                onSelect: { _ in },
                onCancel: {}
            )
            .frame(width: 640, height: 420)
            .background(CodexTheme.background)
            .preferredColorScheme(.dark),
            name: "empty-global-search-no-result",
            output: output
        )
    }

    private func render<V: View>(_ view: V, name: String, output: URL, settle: TimeInterval = 0.15) throws {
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
            throw NSError(domain: "GoldenPath", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法创建 \(name) 位图"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            window.orderOut(nil)
            throw NSError(domain: "GoldenPath", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法编码 \(name)"])
        }
        window.orderOut(nil)
        let url = output.appendingPathComponent("\(name).png")
        try data.write(to: url)
        print("GOLDEN_SNAPSHOT=\(url.path) size=\(Int(width))x\(Int(height))")
    }
}
