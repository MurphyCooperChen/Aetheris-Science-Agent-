import Foundation

/// One user-visible item in an assistant turn's execution timeline.
///
/// The model deliberately contains only data already persisted in
/// `AgentMessage`/`AgentRunState`. It never invents reasoning when a provider
/// did not return one.
struct AgentActivityItem: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case reasoning
        case tool
        case standaloneTool
        case modelPhase
    }

    var id: String
    var kind: Kind
    var title: String
    var detail: String
    var arguments: String?
    var result: String?
    var status: ToolCallStatus?
    var callID: String?
    var toolName: String?
    var literatureItems: [LiteratureReference]?

    var statusTitle: String? {
        guard let status else { return nil }
        switch status {
        case .running: return "运行中"
        case .completed: return "已完成"
        case .awaitingApproval: return "等待批准"
        case .rejected: return "已拒绝"
        case .failed: return "失败"
        }
    }
}

struct AgentTurnActivity: Equatable {
    var reasoning: [AgentActivityItem] = []
    var tools: [AgentActivityItem] = []
    var orphanTools: [AgentActivityItem] = []

    var isEmpty: Bool {
        reasoning.isEmpty && tools.isEmpty && orphanTools.isEmpty
    }

    var failureCount: Int {
        tools.filter { $0.status == .failed || $0.status == .rejected }.count
            + orphanTools.filter { $0.status == .failed || $0.status == .rejected }.count
    }

    var needsAttention: Bool {
        tools.contains { $0.status == .awaitingApproval || $0.status == .failed || $0.status == .rejected }
            || orphanTools.contains { $0.status == .awaitingApproval || $0.status == .failed || $0.status == .rejected }
    }

    var isRunning: Bool {
        tools.contains { $0.status == .running } || orphanTools.contains { $0.status == .running }
    }
}

enum SavedNoteLocator {
    static func artifactIDs(in results: [String?]) -> Set<UUID> {
        let text = results.compactMap { $0 }.joined(separator: "\n")
        guard let regex = try? NSRegularExpression(pattern: #"产物 ID：([0-9A-Fa-f-]{36})"#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { match in
            guard let token = Range(match.range(at: 1), in: text) else { return nil }
            return UUID(uuidString: String(text[token]))
        })
    }
}

enum AgentActivityTitle {
    static func tool(_ name: String) -> String {
        switch name {
        case "list_project_resources": return "盘点项目资料"
        case "read_project_notes": return "读取项目笔记"
        case "read_paper": return "阅读论文文本"
        case "read_dataset_summary": return "检查数据集"
        case "analyze_dataset": return "运行数据集统计分析"
        case "chemistry_descriptors": return "计算分子描述符"
        case "search_literature": return "检索 Crossref 文献"
        case "propose_research_note": return "准备研究笔记"
        case "browser_navigate": return "浏览器打开网页"
        case "browser_snapshot": return "读取网页快照"
        case "browser_click": return "点击网页元素"
        case "browser_type": return "填写网页输入框"
        case "browser_scroll": return "滚动网页"
        case "browser_extract_references": return "提取网页题录候选"
        default:
            let cleaned = name.replacingOccurrences(of: "_", with: " ")
            return cleaned.isEmpty ? "工具调用" : cleaned
        }
    }

    static func icon(_ name: String) -> String {
        switch name {
        case "search_literature", "browser_extract_references": return "magnifyingglass"
        case "read_paper", "read_project_notes", "list_project_resources": return "doc.text"
        case "read_dataset_summary", "analyze_dataset": return "tablecells"
        case "chemistry_descriptors": return "atom"
        case "propose_research_note": return "note.text.badge.plus"
        case let name where name.hasPrefix("browser_"): return "globe"
        default: return "terminal"
        }
    }
}

@MainActor
enum AgentActivityBuilder {
    /// Collects tool messages belonging to one assistant message. Tool
    /// messages are emitted between assistant wire turns, so the scan stops at
    /// the next user/assistant message.
    static func activity(
        for assistant: AgentMessage,
        in messages: [AgentMessage],
        reasoningVisible: Bool = true
    ) -> AgentTurnActivity {
        var result = AgentTurnActivity()
        if reasoningVisible,
           let reasoning = assistant.reasoningContent?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !reasoning.isEmpty {
            result.reasoning.append(AgentActivityItem(
                id: "reasoning-\(assistant.id.uuidString)",
                kind: .reasoning,
                title: "思考过程",
                detail: reasoning
            ))
        }

        let following = followingToolMessages(after: assistant.id, in: messages)
        let messagesByCallID = Dictionary(
            following.compactMap { message -> (String, AgentMessage)? in
                guard let id = message.toolCallID, !id.isEmpty else { return nil }
                return (id, message)
            },
            uniquingKeysWith: { first, second in
                // Later records contain the final result.
                second.createdAt >= first.createdAt ? second : first
            }
        )

        for call in assistant.toolCalls {
            let toolMessage = messagesByCallID[call.id]
            let effectiveCallStatus: ToolCallStatus = call.status == .running && toolMessage != nil ? .completed : call.status
            let status = toolMessage.map { status(from: $0, fallback: effectiveCallStatus) } ?? call.status
            let toolResult = call.result ?? toolMessage?.content
            result.tools.append(AgentActivityItem(
                id: "tool-\(call.id)",
                kind: .tool,
                title: AgentActivityTitle.tool(call.name),
                detail: argumentSummary(call.argumentsJSON),
                arguments: prettyJSON(call.argumentsJSON),
                result: toolResult,
                status: status,
                callID: call.id,
                toolName: call.name,
                literatureItems: toolMessage?.literatureItems
            ))
        }
        return result
    }

    /// Legacy conversations may contain tool messages without a preceding
    /// assistant tool-call record. They are shown separately rather than
    /// discarded with all `.tool` rows.
    static func orphanToolMessages(in messages: [AgentMessage]) -> [AgentMessage] {
        let assistantCallIDs = Set(messages.flatMap { $0.toolCalls.map(\.id) })
        return messages.filter { message in
            guard message.role == .tool else { return false }
            if let id = message.toolCallID, !id.isEmpty {
                return !assistantCallIDs.contains(id)
            }
            return true
        }
    }

    static func standalone(message: AgentMessage) -> AgentActivityItem {
        let name = message.toolName ?? "工具"
        return AgentActivityItem(
            id: "legacy-tool-\(message.id.uuidString)",
            kind: .standaloneTool,
            title: AgentActivityTitle.tool(name),
            detail: "历史工具记录",
            arguments: nil,
            result: message.content,
            status: status(from: message, fallback: .completed),
            callID: message.toolCallID,
            toolName: name,
            literatureItems: message.literatureItems
        )
    }

    /// 流式阶段可用的步骤流。
    ///
    /// 传入已持久化的消息后，会跳过已经出现在对话消息里的步骤与思考摘要，
    /// 避免常驻步骤流与消息内容重复显示。未传消息时保持旧行为（全部展示）。
    static func liveActivity(state: AgentRunState, persistedMessages: [AgentMessage] = []) -> AgentTurnActivity {
        var activity = AgentTurnActivity()
        let persistedReasoning = Set(
            persistedMessages.compactMap {
                $0.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        )
        for (index, summary) in state.reasoningSummaries.enumerated() {
            let reasoning = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reasoning.isEmpty, !persistedReasoning.contains(reasoning) else { continue }
            activity.reasoning.append(AgentActivityItem(
                id: "live-reasoning-\(index)",
                kind: .reasoning,
                title: "思考摘要",
                detail: reasoning
            ))
        }
        // 正在进行的那一轮 assistant 消息在工具执行前就已写入，其中已经包含
        // running 的工具调用；这里不再重复绘制。
        let persistedCallIDs = Set(persistedMessages.flatMap { $0.toolCalls.map(\.id) })
            .union(persistedMessages.compactMap { $0.role == .tool ? $0.toolCallID : nil })
        activity.tools = state.steps.enumerated().compactMap { index, step in
            guard !persistedCallIDs.contains(step.id) else { return nil }
            return AgentActivityItem(
                id: "live-\(step.id)-\(index)",
                kind: .tool,
                title: step.title,
                detail: step.detail,
                arguments: nil,
                result: nil,
                status: step.status,
                callID: step.id,
                toolName: nil
            )
        }
        return activity
    }

    static func phaseTitle(state: AgentRunState) -> String {
        if let approval = state.activeApproval {
            return "等待你处理：\(approval.displayTitle)"
        }
        if let last = state.steps.last {
            switch last.status {
            case .running: return "\(last.title)…"
            case .awaitingApproval: return "等待批准：\(last.title)"
            case .failed: return "\(last.title)失败"
            case .rejected: return "\(last.title)已拒绝"
            case .completed: break
            }
        }
        if !state.streamingText.isEmpty { return "正在生成回答…" }
        return "等待模型响应…"
    }

    private static func followingToolMessages(after id: UUID, in messages: [AgentMessage]) -> [AgentMessage] {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return [] }
        var collected: [AgentMessage] = []
        for message in messages[(index + 1)...] {
            if message.role == .user || message.role == .assistant { break }
            if message.role == .tool { collected.append(message) }
        }
        return collected
    }

    private static func status(from message: AgentMessage, fallback: ToolCallStatus) -> ToolCallStatus {
        // Tool result messages do not currently persist their status. Use the
        // matching call whenever possible; only infer obvious failures from
        // text for legacy records.
        let text = message.content.lowercased()
        if text.hasPrefix("请求中断") || text.contains("用户拒绝") || text.contains("已拒绝") {
            return .rejected
        }
        if text.contains("执行失败") || text.hasPrefix("错误：") || text.hasPrefix("失败：") {
            return .failed
        }
        return fallback
    }

    private static func argumentSummary(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return json.isEmpty ? "无参数" : "参数已提供"
        }
        let preferred = ["query", "paper_id", "dataset_id", "title", "smiles", "start_page"]
        for key in preferred {
            if let value = object[key] as? String, !value.isEmpty {
                let clean = value.replacingOccurrences(of: "\n", with: " ")
                return "\(key): \(clean.count > 160 ? String(clean.prefix(160)) + "…" : clean)"
            }
            if let value = object[key] as? NSNumber {
                return "\(key): \(value.stringValue)"
            }
        }
        return object.isEmpty ? "无参数" : "\(object.count) 个参数"
    }

    private static func prettyJSON(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let formatted = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: formatted, encoding: .utf8) else {
            return json.isEmpty ? nil : json
        }
        return text
    }
}

/// 常驻的单行步骤摘要。
///
/// PM 规格：步骤流不能藏在两级折叠后，必须直接显示
/// 「已完成 N 步 · 关键动作 · 耗时」；运行中显示当前步骤。
struct AgentTurnStepSummary: Equatable {
    var totalSteps: Int
    var completedSteps: Int
    var runningTitle: String?
    var keyActions: [String]
    var duration: TimeInterval?
    var isRunning: Bool
    var failureCount: Int

    var hasSteps: Bool { totalSteps > 0 }

    var headline: String {
        var parts: [String] = []
        if totalSteps == 0 {
            parts.append(isRunning ? "正在准备回答" : "本轮没有工具步骤")
        } else if isRunning {
            parts.append("已完成 \(completedSteps)/\(totalSteps) 步")
        } else {
            parts.append("已完成 \(totalSteps) 步")
        }
        if isRunning, let runningTitle, !runningTitle.isEmpty {
            parts.append("当前：\(runningTitle)")
        } else if !keyActions.isEmpty {
            parts.append(keyActions.joined(separator: "、"))
        }
        if failureCount > 0 {
            parts.append("\(failureCount) 步未成功")
        }
        if let durationText = Self.durationText(duration) {
            parts.append("用时 \(durationText)")
        }
        return parts.joined(separator: " · ")
    }

    /// 面向用户的时长文案；nil 表示没有可靠的耗时数据，宁可不显示。
    static func durationText(_ seconds: TimeInterval?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 1 { return "不到 1 秒" }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        if total < 3_600 {
            let minutes = total / 60
            let remainder = total % 60
            return remainder == 0 ? "\(minutes) 分" : "\(minutes) 分 \(remainder) 秒"
        }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        return minutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(minutes) 分"
    }
}

enum AgentTurnSummaryBuilder {
    static func summary(
        activity: AgentTurnActivity,
        duration: TimeInterval?,
        isRunning: Bool,
        maxActions: Int = 3
    ) -> AgentTurnStepSummary {
        let steps = activity.tools + activity.orphanTools
        var seenTitles = Set<String>()
        var keyActions: [String] = []
        var runningTitle: String?
        for step in steps {
            if step.status == .running, runningTitle == nil {
                runningTitle = step.title
            }
            if seenTitles.insert(step.title).inserted {
                keyActions.append(step.title)
            }
        }
        return AgentTurnStepSummary(
            totalSteps: steps.count,
            completedSteps: steps.filter { $0.status == .completed }.count,
            runningTitle: runningTitle,
            keyActions: Array(keyActions.prefix(max(0, maxActions))),
            duration: duration,
            isRunning: isRunning,
            failureCount: activity.failureCount
        )
    }
}
