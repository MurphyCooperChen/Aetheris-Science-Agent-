import Foundation

/// 可接力的项目记忆：Markdown 原文保存在任务目录与项目根目录。
/// 只记录目标、决策、状态、证据线索、产物和下一步，不写入密钥或完整对话。
enum MissionMemory {
    static let fileName = "PROJECT_MEMORY.md"

    static func update(mission: ResearchMission, directory: URL, workflow: ResearchWorkflow? = nil) {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let memoryURL = directory.appendingPathComponent(fileName)
        let previous = (try? String(contentsOf: memoryURL, encoding: .utf8)) ?? ""
        let text = render(mission: mission, previous: previous, workflow: workflow, directory: directory)
        let data = Data(text.utf8)
        try? data.write(to: memoryURL, options: .atomic)

        // 项目根目录保留最近一次任务的接力记忆，便于新会话/上下文丢失后读取。
        let projectMemory = directory.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(fileName)
        if projectMemory.path.hasPrefix(directory.deletingLastPathComponent().deletingLastPathComponent().path) {
            try? data.write(to: projectMemory, options: .atomic)
        }
    }

    static func render(mission: ResearchMission, previous: String, workflow: ResearchWorkflow?, directory: URL? = nil) -> String {
        let marker = "<!-- aetheris:mission:\(mission.id.uuidString) -->"
        let goal = """
        # 项目记忆

        \(marker)
        > 本文件由 Aetheris 在任务执行时自动更新，用于上下文压缩、重启和接力。不要记录 API Key、Cookie、密码或完整私有对话。

        ## 当前研究目标

        \(mission.question)

        - Mission：`\(mission.id.uuidString)`
        - 状态：\(mission.status.displayName)
        - 最近更新：\(ISO8601DateFormatter().string(from: Date()))
        - 交付格式：\(mission.deliverables.items.map(\.title).sorted().joined(separator: "、"))；证据链默认保留
        - 工作流：\(workflow.map { "`\($0.id.uuidString)` · \($0.nodes.count) 个执行节点 / \($0.edges.count) 条连线" } ?? "尚未生成")
        """

        let stages = mission.tasks.isEmpty ? "尚未完成规划。" : mission.tasks.map { task in
            var line = "- [\(task.status.displayName)] **\(task.title)** (`\(task.id.uuidString.prefix(8))`)"
            if let error = task.errorSummary, !error.isEmpty {
                line += "\n  - 错误：\(error.prefix(600))"
            } else if !task.outputSummary.isEmpty {
                line += "\n  - 结果：\(task.outputSummary.prefix(600).replacingOccurrences(of: "\n", with: " "))"
            }
            if !task.outputFiles.isEmpty {
                line += "\n  - 文件：\(task.outputFiles.prefix(12).joined(separator: ", "))"
            }
            return line
        }.joined(separator: "\n")

        let artifacts = mission.artifacts.suffix(40).map { "- `\($0.relativePath)` (\($0.kind)\($0.sha256.map { ", sha256:\($0.prefix(12))" } ?? ""))" }
            .joined(separator: "\n")

        let events = mission.events.suffix(20).reversed().map { event in
            "- \(event.title)" + (event.detail.isEmpty ? "" : "：\(event.detail.prefix(500).replacingOccurrences(of: "\n", with: " "))")
        }.joined(separator: "\n")

        let evidence = evidenceSummary(directory: directory)
        let next = nextStep(mission: mission)

        var sections = [
            goal,
            "## 阶段状态\n\n\(stages)",
            "## 证据与引用\n\n\(evidence)",
            "## 产物清单\n\n\(artifacts.isEmpty ? "暂无登记产物。" : artifacts)",
            "## 最近执行动态\n\n\(events.isEmpty ? "暂无。" : events)",
            "## 下一步 / 接力说明\n\n\(next)"
        ]

        // 保留用户或上一轮 Agent 写在文件末尾的手工补充，避免自动更新覆盖。
        let manualMarker = "## 手工补充"
        if let range = previous.range(of: manualMarker) {
            let manual = String(previous[range.lowerBound...])
            if manual.count < 20_000 { sections.append(manual) }
        } else {
            sections.append("## 手工补充\n\n（可在此记录额外约束；自动更新会保留本节。）")
        }
        return sections.joined(separator: "\n\n") + "\n"
    }

    /// 同步读取少量证据摘要；完整矩阵仍以 evidence.json 为准。
    static func evidenceSummary(directory: URL?) -> String {
        guard let directory else { return "证据矩阵将在证据综合阶段生成。" }
        let url = directory.appendingPathComponent("evidence.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "证据矩阵尚未生成。"
        }
        let items = (object["items"] as? [[String: Any]]) ?? (object["claims"] as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return "evidence.json 尚无已登记主张。" }
        let summary = items.prefix(20).map { item -> String in
            let claim = (item["claim"] as? String) ?? (item["statement"] as? String) ?? "未命名主张"
            let stance = (item["stance"] as? String) ?? (item["status"] as? String) ?? "unknown"
            let sources = (item["sourceIDs"] as? [String]) ?? (item["sources"] as? [String]) ?? []
            return "- [\(stance)] \(claim.prefix(300)) · 来源：\(sources.prefix(4).joined(separator: ", "))"
        }.joined(separator: "\n")
        return "共读取 \(items.count) 条主张（最多展示 20 条）：\n\(summary)"
    }

    private static func nextStep(mission: ResearchMission) -> String {
        if let pause = mission.pauseMessage, !pause.isEmpty {
            return "先处理暂停原因：\(pause.prefix(1_000))。恢复后从失败节点继续，已完成节点可复用缓存。"
        }
        switch mission.status {
        case .planning: return "等待规划完成，随后生成执行图并开始检索与证据综合。"
        case .running: return "继续调度当前 DAG；完成后核对证据链、产物清单和 PROJECT_MEMORY.md。"
        case .succeeded: return "核对报告中的事实、引文与局限；按需追加网站/幻灯片，或提出修改意见。"
        case .failed: return "查看失败阶段和最近错误，修正后从失败处继续。"
        case .cancelled: return "用户已停止；可从当前状态继续或新建任务。"
        default: return "等待用户确认目标与交付格式。"
        }
    }
}
