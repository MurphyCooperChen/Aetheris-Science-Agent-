import Foundation

// MARK: - 阈值与预算

/// P0 Context Compaction 的三级动作。
/// - micro：免费层，不调 LLM，把旧 tool_result 原地折叠为一行占位。
/// - full：摘要层，独立单轮 LLM 调用（不带工具），生成结构化交接摘要。
/// - forced：摘要后仍超预算时的兜底，逐条删最老消息。
enum AgentCompactionKind: String, Codable, Equatable {
    case micro
    case full
    case forced
}

enum AgentCompactionThresholds {
    /// 70%：microcompact。
    static let micro = 0.70
    /// 83%：full compact。
    static let full = 0.83
    /// 95%：强制压缩兜底。
    static let forced = 0.95

    static func kind(forRatio ratio: Double) -> AgentCompactionKind? {
        if ratio >= forced { return .forced }
        if ratio >= full { return .full }
        if ratio >= micro { return .micro }
        return nil
    }
}

struct AgentCompactionDecision: Equatable {
    var kind: AgentCompactionKind
    /// 已用 token / 模型上下文窗口 token。
    var ratio: Double
    var tokens: Int
    var budgetTokens: Int
}

enum AgentCompactionPlanner {
    /// 近端保留的最近 tool_result 条数。
    static let keepRecentToolResults = 4
    /// 摘要后保留的原文 token 预算。
    static let nearTailTokens = 16_000
    static let minimumTailMessages = 4
    static let minimumKeepMessages = 8

    /// 与 AgentContextBlock.estimatedTokens 一致的保守折算。
    static func estimatedTokens(characters: Int) -> Int {
        max(1, Int(ceil(Double(max(0, characters)) / 3.0)))
    }

    static func tokenBudget(for profile: ModelProfile) -> Int {
        max(8_000, profile.contextWindowTokens)
    }

    static func decision(characters: Int, profile: ModelProfile) -> AgentCompactionDecision? {
        let tokens = estimatedTokens(characters: characters)
        let budget = tokenBudget(for: profile)
        let ratio = Double(tokens) / Double(budget)
        guard let kind = AgentCompactionThresholds.kind(forRatio: ratio) else { return nil }
        return AgentCompactionDecision(kind: kind, ratio: ratio, tokens: tokens, budgetTokens: budget)
    }
}

// MARK: - 可观测性字段（P5）

/// 上游未返回 usage；按字符数折算，用 estimated 明确标注。
struct AgentRunTokenUsage: Codable, Equatable {
    var input: Int
    var output: Int
    var estimated: Bool = true
}

/// 压缩事件写入 timeline 的固定字段。
struct AgentCompactionTimeline: Codable, Equatable {
    var kind: String
    var threshold: Double
    var tokensBefore: Int
    var tokensAfter: Int
    var tailMessages: Int?
    var failed: Bool?
}

// MARK: - 摘要 schema

struct AgentCompactionFileReference: Codable, Equatable {
    var path: String
    var role: String
    var snippet: String

    init(path: String, role: String = "read", snippet: String = "") {
        self.path = path
        self.role = role
        self.snippet = snippet
    }
}

/// 摘要字段固定；`user_messages_verbatim` 由运行时就地覆盖为真实用户原话，
/// 不依赖模型保真。
struct AgentCompactionSummary: Codable, Equatable {
    var intent: String
    var constraints: [String]
    var files: [AgentCompactionFileReference]
    var errorsAndFixes: [String]
    var decisions: [String]
    var discoveries: [String]
    var userMessagesVerbatim: [String]
    var pendingTasks: [String]
    var currentWork: String
    var nextStep: String

    init(
        intent: String = "",
        constraints: [String] = [],
        files: [AgentCompactionFileReference] = [],
        errorsAndFixes: [String] = [],
        decisions: [String] = [],
        discoveries: [String] = [],
        userMessagesVerbatim: [String] = [],
        pendingTasks: [String] = [],
        currentWork: String = "",
        nextStep: String = ""
    ) {
        self.intent = intent
        self.constraints = constraints
        self.files = files
        self.errorsAndFixes = errorsAndFixes
        self.decisions = decisions
        self.discoveries = discoveries
        self.userMessagesVerbatim = userMessagesVerbatim
        self.pendingTasks = pendingTasks
        self.currentWork = currentWork
        self.nextStep = nextStep
    }

    enum CodingKeys: String, CodingKey {
        case intent
        case constraints
        case files
        case errorsAndFixes = "errors_and_fixes"
        case decisions
        case discoveries
        case userMessagesVerbatim = "user_messages_verbatim"
        case pendingTasks = "pending_tasks"
        case currentWork = "current_work"
        case nextStep = "next_step"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        intent = try c.decodeIfPresent(String.self, forKey: .intent) ?? ""
        constraints = try c.decodeIfPresent([String].self, forKey: .constraints) ?? []
        files = (try? c.decodeIfPresent([AgentCompactionFileReference].self, forKey: .files)) ?? []
        errorsAndFixes = try c.decodeIfPresent([String].self, forKey: .errorsAndFixes) ?? []
        decisions = try c.decodeIfPresent([String].self, forKey: .decisions) ?? []
        discoveries = try c.decodeIfPresent([String].self, forKey: .discoveries) ?? []
        userMessagesVerbatim = try c.decodeIfPresent([String].self, forKey: .userMessagesVerbatim) ?? []
        pendingTasks = try c.decodeIfPresent([String].self, forKey: .pendingTasks) ?? []
        currentWork = try c.decodeIfPresent(String.self, forKey: .currentWork) ?? ""
        nextStep = try c.decodeIfPresent(String.self, forKey: .nextStep) ?? ""
    }

    var isEmpty: Bool {
        intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && userMessagesVerbatim.isEmpty
            && constraints.isEmpty
            && pendingTasks.isEmpty
    }

    /// 落盘到 conversation-summary.md，也作为压缩后的系统上下文。
    func markdown(createdAt: Date = Date()) -> String {
        var lines: [String] = ["# 会话压缩摘要", ""]
        let formatter = ISO8601DateFormatter()
        lines.append("- 生成时间：\(formatter.string(from: createdAt))")
        lines.append("- 任务意图：\(intent)")
        lines.append("")
        appendList("用户硬约束 / 否定指令（逐字）", constraints, to: &lines)
        if !files.isEmpty {
            lines.append("## 涉及文件")
            for file in files {
                let snippet = file.snippet.isEmpty ? "" : "：\(file.snippet)"
                lines.append("- \(file.path)（\(file.role)）\(snippet)")
            }
            lines.append("")
        }
        appendList("错误与修复", errorsAndFixes, to: &lines)
        appendList("关键决策", decisions, to: &lines)
        appendList("发现", discoveries, to: &lines)
        if !userMessagesVerbatim.isEmpty {
            lines.append("## 全部用户原话（逐字）")
            for (index, message) in userMessagesVerbatim.enumerated() {
                lines.append("### 用户第 \(index + 1) 条")
                for line in message.components(separatedBy: .newlines) {
                    lines.append("> \(line)")
                }
                lines.append("")
            }
        }
        appendList("待办", pendingTasks, to: &lines)
        lines.append("## 当前工作")
        lines.append(currentWork.isEmpty ? "未确认" : currentWork)
        lines.append("")
        lines.append("## 下一步")
        lines.append(nextStep.isEmpty ? "未确认" : nextStep)
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func appendList(_ title: String, _ values: [String], to lines: inout [String]) {
        guard !values.isEmpty else { return }
        lines.append("## \(title)")
        for value in values where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("- \(value)")
        }
        lines.append("")
    }
}

enum AgentCompactionSummaryParser {
    /// 删除 `<analysis>` 草稿段后，取 `<summary>` 内的 JSON。
    static func parse(_ text: String) -> AgentCompactionSummary? {
        let withoutAnalysis = removingTag("analysis", from: text)
        let payload = section(named: "summary", in: withoutAnalysis) ?? withoutAnalysis
        guard let start = payload.firstIndex(of: "{"),
              let end = payload.lastIndex(of: "}"),
              start < end else { return nil }
        let json = String(payload[start...end])
        guard let data = json.data(using: .utf8),
              let summary = try? JSONDecoder().decode(AgentCompactionSummary.self, from: data),
              !summary.intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !summary.userMessagesVerbatim.isEmpty else { return nil }
        return summary
    }

    static func removingTag(_ tag: String, from text: String) -> String {
        var result = text
        while let start = result.range(of: "<\(tag)>"),
              let end = result.range(of: "</\(tag)>", range: start.upperBound..<result.endIndex) {
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return result
    }

    static func section(named tag: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(tag)>"),
              let end = text.range(of: "</\(tag)>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }
}

enum AgentCompactionFailure: LocalizedError, Equatable {
    case invalidSummary

    var errorDescription: String? {
        switch self {
        case .invalidSummary: "压缩摘要不符合约定 schema（缺少 <summary> JSON 或 intent 为空）"
        }
    }
}

enum AgentCompactionPrompts {
    /// 独立单轮摘要调用：不带工具，只输出 analysis + summary。
    static let summarySystemPrompt = """
    你是 Aetheris 的会话压缩器。输入是一段即将被压缩的 Agent 对话历史。
    任务：生成交接摘要，使后续模型能无损继续当前任务。不得调用工具，只输出下面两个 XML 段。

    <analysis>
    不超过 400 字的草稿：任务目标、已做决定、尚未完成的步骤。
    </analysis>
    <summary>
    {"intent":"当前任务意图","constraints":["用户原话中的硬约束或否定指令，逐字引用"],"files":[{"path":"路径","role":"read|write","snippet":"不超过 200 字"}],"errors_and_fixes":["错误与修复"],"decisions":["关键决策"],"discoveries":["关键发现"],"user_messages_verbatim":["用户每一轮的原始消息，逐字，不得改写或省略"],"pending_tasks":["待办"],"current_work":"当前正在做的事","next_step":"下一步，须引用原文"}
    </summary>

    硬性要求：
    1. user_messages_verbatim 必须逐条保留全部用户原话，不得摘要、改写或合并。
    2. constraints 只收录用户明确说过的限制或否定指令，逐字引用。
    3. 不确定的内容写“未确认”，不要编造论文、数据、路径或工具结果。
    4. 只输出上述两个 XML 段，不要输出任何其他文字。
    """
}

// MARK: - 压缩算法

struct AgentMicrocompactResult: Equatable {
    var messages: [AgentMessage]
    var folded: Int
    var charactersBefore: Int
    var charactersAfter: Int
}

struct AgentTrimResult: Equatable {
    var messages: [AgentMessage]
    var dropped: Int
}

enum AgentCompactionEngine {
    static let placeholderPrefix = "[旧工具结果已折叠"

    static func messageCharacters(_ message: AgentMessage) -> Int {
        message.content.count + message.toolCalls.reduce(0) { $0 + $1.argumentsJSON.count }
    }

    static func characters(_ messages: some Collection<AgentMessage>) -> Int {
        messages.reduce(0) { $0 + messageCharacters($1) }
    }

    /// 旧 tool_result 原地折叠；最近 `keepRecentToolResults` 条保持原样。
    /// 图片一律替换为 `[image]`，避免把 base64 留在上下文里。
    static func microcompact(
        _ messages: [AgentMessage],
        keepRecentToolResults: Int = AgentCompactionPlanner.keepRecentToolResults
    ) -> AgentMicrocompactResult {
        let charactersBefore = characters(messages)
        var result = messages
        var folded = 0
        let toolIndices = messages.indices.filter { messages[$0].role == .tool }
        let keep = max(0, min(keepRecentToolResults, toolIndices.count))
        for index in toolIndices.dropLast(keep) {
            let content = result[index].content
            if content.hasPrefix(placeholderPrefix) { continue }
            if content.contains("data:image/") {
                result[index].content = "[image]"
                folded += 1
            } else if content.count > 400 {
                let name = result[index].toolName ?? "tool"
                result[index].content = "\(placeholderPrefix)：\(name)，原文 \(content.count) 字符。需要时重新调用工具。]"
                folded += 1
            }
        }
        return AgentMicrocompactResult(
            messages: result,
            folded: folded,
            charactersBefore: charactersBefore,
            charactersAfter: characters(result)
        )
    }

    /// 从末尾向前累计原文，返回近端尾巴的起始下标。
    /// 边界会向回扩展到发起工具调用的 assistant 消息，避免把 tool_result 与
    /// 它的 tool_use 拆开。
    static func nearTailCut(
        _ messages: [AgentMessage],
        tokenBudget: Int = AgentCompactionPlanner.nearTailTokens,
        minimumKeep: Int = AgentCompactionPlanner.minimumTailMessages
    ) -> Int {
        guard !messages.isEmpty else { return 0 }
        var used = 0
        var index = messages.count
        while index > 0 {
            let candidate = index - 1
            let cost = AgentCompactionPlanner.estimatedTokens(characters: messageCharacters(messages[candidate]))
            if used + cost > tokenBudget && messages.count - index >= minimumKeep { break }
            used += cost
            index = candidate
        }
        return safeBoundary(messages, index: index, minimumKeep: minimumKeep)
    }

    /// 删除最老消息直到满足 token 目标，保留至少 `minimumKeep` 条。
    static func trimOldest(
        _ messages: [AgentMessage],
        targetTokens: Int,
        minimumKeep: Int = AgentCompactionPlanner.minimumKeepMessages
    ) -> AgentTrimResult {
        guard !messages.isEmpty else { return AgentTrimResult(messages: [], dropped: 0) }
        var remainingCharacters = characters(messages)
        guard AgentCompactionPlanner.estimatedTokens(characters: remainingCharacters) > targetTokens else {
            return AgentTrimResult(messages: messages, dropped: 0)
        }
        let minimum = max(1, min(minimumKeep, messages.count))
        var index = 0
        while index < messages.count - minimum,
              AgentCompactionPlanner.estimatedTokens(characters: remainingCharacters) > targetTokens {
            remainingCharacters -= messageCharacters(messages[index])
            index += 1
        }
        let boundary = safeBoundary(messages, index: index, minimumKeep: minimum)
        return AgentTrimResult(messages: Array(messages[boundary...]), dropped: boundary)
    }

    /// 返回安全起点：不落在 tool_result 上（否则会缺对应的 tool_use）。
    static func safeBoundary(_ messages: [AgentMessage], index: Int, minimumKeep: Int) -> Int {
        guard !messages.isEmpty else { return 0 }
        var boundary = min(max(0, index), max(0, messages.count - max(1, minimumKeep)))
        if boundary < messages.count, messages[boundary].role == .tool {
            var back = boundary
            while back > 0 && messages[back - 1].role == .tool { back -= 1 }
            if back > 0 { boundary = back - 1 }
        }
        return boundary
    }

    /// 真实用户原话：压缩后由运行时就地覆盖摘要的同名字段。
    /// 优先保留最近的消息；超预算时显式标注被省略的条数，避免摘要比原文还大。
    static func verbatimUserMessages(
        in messages: [AgentMessage],
        limit: Int = 40,
        perMessageLimit: Int = 4_000,
        totalLimit: Int = 24_000
    ) -> [String] {
        let users = messages.filter { $0.role == .user }.map(\.content).suffix(limit)
        var kept: [String] = []
        var remaining = totalLimit
        for message in users.reversed() {
            var clipped = message
            if clipped.count > perMessageLimit {
                clipped = String(clipped.prefix(perMessageLimit)) + "\n…[本条用户原话过长，已截断]"
            }
            if clipped.count > remaining {
                if remaining > 500 {
                    kept.append(String(clipped.prefix(remaining)) + "\n…[压缩预算截断]")
                }
                break
            }
            kept.append(clipped)
            remaining -= clipped.count
        }
        var result = Array(kept.reversed())
        let missing = users.count - result.count
        if missing > 0 {
            result.insert("…[更早的 \(missing) 条用户消息因压缩预算未逐字保留]", at: 0)
        }
        return result
    }
}

// MARK: - 压后丢任务告警

enum AgentCompactionObservation {
    static let taskLossPatterns = [
        "接下来做什么",
        "你想让我",
        "需要我做什么",
        "请告诉我下一步",
        "你希望我",
        "接下来您想",
        "what would you like me to do next",
        "what should i do next"
    ]

    /// 摘要后模型反问“接下来做什么”视为可能丢失任务；只对短回复生效，
    /// 避免长报告里出现同义句时误报。
    static func looksLikeTaskLoss(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 600 else { return false }
        let lowered = trimmed.lowercased()
        return taskLossPatterns.contains { lowered.contains($0) }
    }
}

// MARK: - 压缩点（随会话持久化）

struct AgentConversationCompaction: Codable, Equatable {
    var summary: AgentCompactionSummary?
    var summaryMarkdown: String?
    /// 已被摘要覆盖的前缀消息条数；其后的消息按原文进入近端尾巴。
    var coveredMessageCount: Int
    var createdAt: Date
    var tokensBefore: Int
    var tokensAfter: Int
    var threshold: Double
    var kind: String
    var failed: Bool = false

    init(
        summary: AgentCompactionSummary?,
        summaryMarkdown: String?,
        coveredMessageCount: Int,
        createdAt: Date = Date(),
        tokensBefore: Int,
        tokensAfter: Int,
        threshold: Double,
        kind: String,
        failed: Bool = false
    ) {
        self.summary = summary
        self.summaryMarkdown = summaryMarkdown
        self.coveredMessageCount = coveredMessageCount
        self.createdAt = createdAt
        self.tokensBefore = tokensBefore
        self.tokensAfter = tokensAfter
        self.threshold = threshold
        self.kind = kind
        self.failed = failed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decodeIfPresent(AgentCompactionSummary.self, forKey: .summary)
        summaryMarkdown = try c.decodeIfPresent(String.self, forKey: .summaryMarkdown)
        coveredMessageCount = try c.decodeIfPresent(Int.self, forKey: .coveredMessageCount) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        tokensBefore = try c.decodeIfPresent(Int.self, forKey: .tokensBefore) ?? 0
        tokensAfter = try c.decodeIfPresent(Int.self, forKey: .tokensAfter) ?? coveredMessageCount
        threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 0
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? AgentCompactionKind.full.rawValue
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? false
    }
}
