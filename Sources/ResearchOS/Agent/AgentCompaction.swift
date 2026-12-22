import Foundation

enum AgentCompactionLevel: String, Equatable {
    case none
    case microcompact
    case fullCompact
    case forcedCompact
}

/// 以完整对话（而非 system packet）的模型可见字符数估算上下文压力。
/// token 未知时沿用 ModelProfile 的 64k 保守口径。
struct AgentCompactionPolicy: Equatable {
    static let defaultContextWindowTokens = 64_000
    static let defaultCharsPerToken = 3
    static let defaultRecentTailTokenBudget = 17_500

    let contextWindowTokens: Int
    let charsPerToken: Int
    let microcompactRatio: Double
    let fullCompactRatio: Double
    let forcedCompactRatio: Double
    let recentTailTokenBudget: Int
    let shouldDisableAfterFailure: Bool

    let microcompactThresholdCharacters: Int
    let fullCompactThresholdCharacters: Int
    let forcedCompactThresholdCharacters: Int

    var recentTailCharacterBudget: Int {
        recentTailTokenBudget * charsPerToken
    }

    init(
        modelProfile: ModelProfile? = nil,
        contextWindowTokens: Int? = nil,
        unknownContextWindowTokens: Int = AgentCompactionPolicy.defaultContextWindowTokens,
        charsPerToken: Int = AgentCompactionPolicy.defaultCharsPerToken,
        microcompactRatio: Double = 0.70,
        fullCompactRatio: Double = 0.83,
        forcedCompactRatio: Double = 0.95,
        recentTailTokenBudget: Int = AgentCompactionPolicy.defaultRecentTailTokenBudget,
        shouldDisableAfterFailure: Bool = true
    ) {
        let requestedWindow = contextWindowTokens ?? modelProfile?.contextWindowTokens
        let resolvedWindow = requestedWindow.flatMap { $0 > 0 ? $0 : nil }
            ?? max(1, unknownContextWindowTokens)
        self.contextWindowTokens = resolvedWindow
        self.charsPerToken = max(1, charsPerToken)

        func clampedRatio(_ value: Double) -> Double {
            min(1, max(0, value.isFinite ? value : 0))
        }

        let micro = clampedRatio(microcompactRatio)
        let full = max(micro, clampedRatio(fullCompactRatio))
        let forced = max(full, clampedRatio(forcedCompactRatio))
        self.microcompactRatio = micro
        self.fullCompactRatio = full
        self.forcedCompactRatio = forced
        self.recentTailTokenBudget = max(0, recentTailTokenBudget)
        self.shouldDisableAfterFailure = shouldDisableAfterFailure

        let capacity = self.contextWindowTokens * self.charsPerToken
        self.microcompactThresholdCharacters = Int((Double(capacity) * micro).rounded(.up))
        self.fullCompactThresholdCharacters = Int((Double(capacity) * full).rounded(.up))
        self.forcedCompactThresholdCharacters = Int((Double(capacity) * forced).rounded(.up))
    }

    init(profile: ModelProfile, recentTailTokenBudget: Int = AgentCompactionPolicy.defaultRecentTailTokenBudget) {
        self.init(modelProfile: profile, recentTailTokenBudget: recentTailTokenBudget)
    }

    func level(forCharacterCount count: Int) -> AgentCompactionLevel {
        if count >= forcedCompactThresholdCharacters { return .forcedCompact }
        if count >= fullCompactThresholdCharacters { return .fullCompact }
        if count >= microcompactThresholdCharacters { return .microcompact }
        return .none
    }

    func level(for messages: [AgentMessage]) -> AgentCompactionLevel {
        level(forCharacterCount: AgentCompaction.estimatedCharacterCount(of: messages))
    }

    func shouldMicrocompact(characterCount: Int) -> Bool {
        characterCount >= microcompactThresholdCharacters
    }

    func shouldFullCompact(characterCount: Int) -> Bool {
        characterCount >= fullCompactThresholdCharacters
    }
}

enum AgentCompactionError: LocalizedError, Equatable {
    case emptySummary
    case missingIntent
    case missingCurrentWork
    case invalidJSON(String)
    case invalidTail(String)
    case noCharacterReduction(before: Int, after: Int)

    var errorDescription: String? {
        switch self {
        case .emptySummary:
            return "压缩摘要为空，未替换原始对话。"
        case .missingIntent:
            return "压缩摘要缺少 intent，未替换原始对话。"
        case .missingCurrentWork:
            return "压缩摘要缺少 currentWork，未替换原始对话。"
        case .invalidJSON(let detail):
            return "压缩摘要 JSON 无法解析：\(detail)"
        case .invalidTail(let detail):
            return "近期原文不是原对话的连续后缀：\(detail)"
        case .noCharacterReduction(let before, let after):
            return "压缩后字符数未下降（\(before) → \(after)），已保留原始对话。"
        }
    }
}

struct AgentConversationSummary: Codable, Equatable {
    struct File: Codable, Equatable {
        var path: String
        var role: String
        var snippet: String?

        init(path: String, role: String = "", snippet: String? = nil) {
            self.path = path
            self.role = role
            self.snippet = snippet
        }

        enum CodingKeys: String, CodingKey {
            case path
            case filePath = "file_path"
            case filePathCamel = "filePath"
            case role
            case purpose
            case why
            case snippet
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = decodeString(container, keys: [.path, .filePath, .filePathCamel])
            role = decodeString(container, keys: [.role, .purpose, .why])
            snippet = decodeOptionalString(container, keys: [.snippet])
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(path, forKey: .path)
            try container.encode(role, forKey: .role)
            try container.encodeIfPresent(snippet, forKey: .snippet)
        }
    }

    var intent: String
    var constraints: [String]
    var keyConcepts: [String]
    var files: [File]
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
        keyConcepts: [String] = [],
        files: [File] = [],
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
        self.keyConcepts = keyConcepts
        self.files = files
        self.errorsAndFixes = errorsAndFixes
        self.decisions = decisions
        self.discoveries = discoveries
        self.userMessagesVerbatim = userMessagesVerbatim
        self.pendingTasks = pendingTasks
        self.currentWork = currentWork
        self.nextStep = nextStep
    }

    var isEmpty: Bool {
        intent.isEmpty
            && constraints.isEmpty
            && keyConcepts.isEmpty
            && files.isEmpty
            && errorsAndFixes.isEmpty
            && decisions.isEmpty
            && discoveries.isEmpty
            && userMessagesVerbatim.isEmpty
            && pendingTasks.isEmpty
            && currentWork.isEmpty
            && nextStep.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case intent
        case primaryRequest = "primary_request"
        case primaryRequestCamel = "primaryRequest"
        case constraints
        case hardConstraints = "hard_constraints"
        case keyConcepts = "key_concepts"
        case keyConceptsCamel = "keyConcepts"
        case concepts
        case files
        case errorsAndFixes = "errors_and_fixes"
        case errorsAndFixesCamel = "errorsAndFixes"
        case errors
        case decisions
        case discoveries
        case userMessagesVerbatim = "user_messages_verbatim"
        case userMessagesVerbatimCamel = "userMessagesVerbatim"
        case userMessages = "user_messages"
        case allUserMessages = "all_user_messages"
        case pendingTasks = "pending_tasks"
        case pendingTasksCamel = "pendingTasks"
        case tasks
        case currentWork = "current_work"
        case currentWorkCamel = "currentWork"
        case currentWorkUpperCamel = "CurrentWork"
        case currentWorkLiteralCamel = "currentWorkCamel"
        case nextStep = "next_step"
        case nextStepCamel = "nextStep"
        case nextStepUpperCamel = "NextStep"
        case nextStepLiteralCamel = "nextStepCamel"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        intent = decodeString(container, keys: [.intent, .primaryRequest, .primaryRequestCamel])
        constraints = decodeStringArray(container, keys: [.constraints, .hardConstraints])
        keyConcepts = decodeStringArray(container, keys: [.keyConcepts, .keyConceptsCamel, .concepts])
        files = (try? container.decode([File].self, forKey: .files)) ?? []
        errorsAndFixes = decodeStringArray(container, keys: [.errorsAndFixes, .errorsAndFixesCamel, .errors])
        decisions = decodeStringArray(container, keys: [.decisions])
        discoveries = decodeStringArray(container, keys: [.discoveries])
        userMessagesVerbatim = decodeStringArray(container, keys: [
            .userMessagesVerbatim, .userMessagesVerbatimCamel, .userMessages, .allUserMessages
        ])
        pendingTasks = decodeStringArray(container, keys: [.pendingTasks, .pendingTasksCamel, .tasks])
        currentWork = decodeString(container, keys: [.currentWork, .currentWorkCamel, .currentWorkUpperCamel, .currentWorkLiteralCamel])
        nextStep = decodeString(container, keys: [.nextStep, .nextStepCamel, .nextStepUpperCamel, .nextStepLiteralCamel])
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(intent, forKey: .intent)
        try container.encode(constraints, forKey: .constraints)
        try container.encode(keyConcepts, forKey: .keyConcepts)
        try container.encode(files, forKey: .files)
        try container.encode(errorsAndFixes, forKey: .errorsAndFixes)
        try container.encode(decisions, forKey: .decisions)
        try container.encode(discoveries, forKey: .discoveries)
        try container.encode(userMessagesVerbatim, forKey: .userMessagesVerbatim)
        try container.encode(pendingTasks, forKey: .pendingTasks)
        try container.encode(currentWork, forKey: .currentWork)
        try container.encode(nextStep, forKey: .nextStep)
    }

    static func parse(_ raw: String) throws -> AgentConversationSummary {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentCompactionError.emptySummary }
        guard let firstBrace = trimmed.firstIndex(of: "{"),
              let lastBrace = trimmed.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            throw AgentCompactionError.invalidJSON("未找到 JSON 对象")
        }
        let json = String(trimmed[firstBrace...lastBrace])
        do {
            var summary = try JSONDecoder().decode(AgentConversationSummary.self, from: Data(json.utf8))
            // 某些模型/旧实现使用 UpperCamel 或非标准别名；在解码后用原始
            // JSON 补齐空字段，避免 CodingKeys 别名覆盖顺序造成丢值。
            if let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
                func anyString(_ keys: [String]) -> String? {
                    for key in keys {
                        if let value = object[key] as? String, !value.isEmpty { return value }
                    }
                    return nil
                }
                if summary.currentWork.isEmpty {
                    summary.currentWork = anyString(["currentWork", "CurrentWork", "currentWorkCamel", "current_work"]) ?? ""
                }
                if summary.nextStep.isEmpty {
                    summary.nextStep = anyString(["nextStep", "NextStep", "nextStepCamel", "next_step"]) ?? ""
                }
                if summary.intent.isEmpty {
                    summary.intent = anyString(["intent", "primaryRequest", "primary_request"]) ?? ""
                }
            }
            return summary
        } catch {
            throw AgentCompactionError.invalidJSON(error.localizedDescription)
        }
    }

    func validationIssues() -> [String] {
        if isEmpty { return [AgentCompactionError.emptySummary.localizedDescription] }
        var issues: [String] = []
        if intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(AgentCompactionError.missingIntent.localizedDescription)
        }
        if currentWork.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(AgentCompactionError.missingCurrentWork.localizedDescription)
        }
        return issues
    }

    func validate() throws {
        if isEmpty { throw AgentCompactionError.emptySummary }
        if intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AgentCompactionError.missingIntent
        }
        if currentWork.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AgentCompactionError.missingCurrentWork
        }
    }

    func validated() throws -> AgentConversationSummary {
        try validate()
        return self
    }

    func mergingUserMessages(from messages: [AgentMessage]) -> AgentConversationSummary {
        var merged = self
        let deterministic = AgentCompaction.verbatimUserMessages(from: messages)
        var seen = Set(deterministic.map(Self.deduplicationKey))
        var all = deterministic

        for original in userMessagesVerbatim where !original.isEmpty {
            let key = Self.deduplicationKey(original)
            if !seen.contains(key) {
                seen.insert(key)
                all.append(original)
            }
        }
        merged.userMessagesVerbatim = all
        return merged
    }

    private static func deduplicationKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var renderedMarkdown: String {
        var lines = [
            "# 对话交接摘要",
            "",
            "## 意图（intent）",
            intent,
            "",
            "## 硬约束（逐字保留）"
        ]
        appendList(constraints, to: &lines)
        lines += ["", "## 关键概念"]
        appendList(keyConcepts, to: &lines)
        lines += ["", "## 文件"]
        if files.isEmpty {
            lines.append("- （无）")
        } else {
            for file in files {
                let role = file.role.isEmpty ? "未说明用途" : file.role
                var line = "- `\(file.path)` — \(role)"
                if let snippet = file.snippet, !snippet.isEmpty {
                    line += "；片段：\(snippet)"
                }
                lines.append(line)
            }
        }
        lines += ["", "## 错误与修复"]
        appendList(errorsAndFixes, to: &lines)
        lines += ["", "## 决策"]
        appendList(decisions, to: &lines)
        lines += ["", "## 发现"]
        appendList(discoveries, to: &lines)
        lines += ["", "## 用户原话（逐条保留）"]
        if userMessagesVerbatim.isEmpty {
            lines.append("- （无）")
        } else {
            for (index, message) in userMessagesVerbatim.enumerated() {
                lines.append("\(index + 1). \(message)")
            }
        }
        lines += ["", "## 待办任务"]
        appendList(pendingTasks, to: &lines)
        lines += ["", "## 当前工作", currentWork, "", "## 下一步", nextStep]
        return lines.joined(separator: "\n")
    }

    var markdown: String { renderedMarkdown }

    private func appendList(_ values: [String], to lines: inout [String]) {
        if values.isEmpty {
            lines.append("- （无）")
        } else {
            lines.append(contentsOf: values.map { "- \($0)" })
        }
    }
}

private func decodeString<K: CodingKey>(_ container: KeyedDecodingContainer<K>, keys: [K]) -> String {
    for key in keys {
        if let value = try? container.decode(String.self, forKey: key) {
            return value
        }
    }
    return ""
}

private func decodeOptionalString<K: CodingKey>(_ container: KeyedDecodingContainer<K>, keys: [K]) -> String? {
    for key in keys {
        if let value = try? container.decode(String.self, forKey: key) {
            return value
        }
    }
    return nil
}

private func decodeStringArray<K: CodingKey>(_ container: KeyedDecodingContainer<K>, keys: [K]) -> [String] {
    for key in keys {
        if let values = try? container.decode([String].self, forKey: key) {
            return values
        }
        if let value = try? container.decode(String.self, forKey: key) {
            return [value]
        }
    }
    return []
}

enum AgentCompaction {
    static let handoffPrefix = "[CONTEXT CHECKPOINT · 自动压缩交接]"
    static let foldedToolResultPrefix = "[旧工具结果已压缩"

    static func shouldDisableAfterFailure(_ error: Error) -> Bool {
        if case AgentCompactionError.invalidTail = error { return false }
        return true
    }

    static func estimatedCharacterCount(of message: AgentMessage) -> Int {
        var count = message.content.count
        count += message.reasoningContent?.count ?? 0
        count += message.toolCallID?.count ?? 0
        count += message.toolName?.count ?? 0
        count += message.toolCalls.reduce(0) { partial, call in
            partial + call.id.count + call.name.count + call.argumentsJSON.count
        }
        return count
    }

    static func estimatedCharacterCount(of messages: [AgentMessage]) -> Int {
        messages.reduce(0) { $0 + estimatedCharacterCount(of: $1) }
    }

    static func microcompact(messages: [AgentMessage], keepRecentToolResults: Int = 4) -> [AgentMessage] {
        var result = messages
        let toolIndices = messages.indices.filter { messages[$0].role == .tool }
        let keep = max(0, keepRecentToolResults)
        let recentIndices = Set(toolIndices.suffix(keep))

        for index in toolIndices where !recentIndices.contains(index) {
            let original = messages[index]
            if original.content.hasPrefix(foldedToolResultPrefix) { continue }
            let toolName = (original.toolName ?? original.toolCallID ?? "tool")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            result[index].content = "\(foldedToolResultPrefix)：\(toolName)，原文 \(original.content.count) 字符；需要细节时请重新调用工具读取。]"
        }
        return result
    }

    static func verbatimUserMessages(from messages: [AgentMessage]) -> [String] {
        messages.flatMap { message -> [String] in
            guard message.role == .user, !message.content.isEmpty else { return [] }
            if message.content.hasPrefix(handoffPrefix) {
                // 二次压缩不能因为旧交接块不是“原始 user 消息”就丢掉其中
                // 已经逐字保留的用户原话。只提取专门段落，不把整份摘要当作用户原话。
                let lines = message.content.components(separatedBy: "\n")
                guard let start = lines.firstIndex(where: { $0.hasPrefix("## 用户原话") }) else { return [] }
                var values: [String] = []
                for line in lines[(start + 1)...] {
                    if line.hasPrefix("## ") { break }
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("- ") || trimmed.range(of: #"^\d+\. "#, options: .regularExpression) != nil {
                        let value = trimmed.replacingOccurrences(of: #"^\d+\. "#, with: "", options: .regularExpression)
                            .replacingOccurrences(of: "^- ", with: "", options: .regularExpression)
                        if value != "（无）" && !value.isEmpty { values.append(value) }
                    }
                }
                return values
            }
            return [message.content]
        }
    }

    /// recentTail 为希望保留的连续原文后缀；若切断 assistant/tool 调用组，
    /// 会选择最近的安全边界，整组保留或整组移除。
    static func buildCompactedMessages(
        original: [AgentMessage],
        summary: AgentConversationSummary,
        recentTail: [AgentMessage]
    ) throws -> [AgentMessage] {
        let desiredStart: Int
        if let first = recentTail.first {
            guard let index = original.firstIndex(where: { $0.id == first.id }) else {
                throw AgentCompactionError.invalidTail("找不到尾部首条消息")
            }
            guard index + recentTail.count == original.count,
                  original[index..<original.count].map(\.id) == recentTail.map(\.id) else {
                throw AgentCompactionError.invalidTail("必须是连续且完整的后缀")
            }
            desiredStart = index
        } else {
            desiredStart = original.count
        }

        let forbidden = forbiddenToolGroupStarts(in: original)
        let start = nearestSafeStart(to: desiredStart, forbidden: forbidden)
        return try build(original: original, summary: summary, tailStart: start)
    }

    /// recentTail 以 token 为单位；默认 17.5k，按 chars/3 折算。
    static func buildCompactedMessages(
        original: [AgentMessage],
        summary: AgentConversationSummary,
        recentTail: Int = AgentCompactionPolicy.defaultRecentTailTokenBudget,
        charsPerToken: Int = AgentCompactionPolicy.defaultCharsPerToken
    ) throws -> [AgentMessage] {
        let characters = max(0, recentTail) * max(1, charsPerToken)
        let forbidden = forbiddenToolGroupStarts(in: original)
        let suffixCounts = suffixCharacterCounts(original)
        let target = Double(characters)

        var bestStart = 0
        var bestScore = Double.infinity
        for start in 0...original.count where !forbidden[start] {
            let isUserBoundary = start < original.count && original[start].role == .user
            let turnPenalty = (isUserBoundary || start == original.count) ? 0 : max(1, characters) / 10
            let score = abs(Double(suffixCounts[start]) - target) + Double(turnPenalty)
            if score < bestScore - 0.000_1 || (abs(score - bestScore) <= 0.000_1 && start > bestStart) {
                bestScore = score
                bestStart = start
            }
        }

        return try build(original: original, summary: summary, tailStart: bestStart)
    }

    private static func build(
        original: [AgentMessage],
        summary: AgentConversationSummary,
        tailStart: Int
    ) throws -> [AgentMessage] {
        let removedMessages = tailStart == 0 ? [] : Array(original[0..<tailStart])
        // 必须先验证模型摘要本身，再合并确定性用户原话；否则空摘要会因
        // 被填入用户消息而绕过 emptySummary，错误地变成 missingIntent。
        try summary.validate()
        let merged = summary.mergingUserMessages(from: removedMessages)
        try merged.validate()

        let handoff = AgentMessage(
            role: .user,
            content: handoffPrefix + "\n\n" + merged.renderedMarkdown
        )
        var compacted = [handoff]
        if tailStart < original.count {
            compacted.append(contentsOf: original[tailStart...])
        }

        let before = estimatedCharacterCount(of: original)
        let after = estimatedCharacterCount(of: compacted)
        guard after < before else {
            throw AgentCompactionError.noCharacterReduction(before: before, after: after)
        }
        return compacted
    }

    /// forbidden[s] 表示从 s 开始保留后缀会拆散某个 assistant/tool 组。
    private static func forbiddenToolGroupStarts(in messages: [AgentMessage]) -> [Bool] {
        let count = messages.count
        var ownerByCallID: [String: Int] = [:]
        for (index, message) in messages.enumerated() where message.role == .assistant {
            for call in message.toolCalls {
                ownerByCallID[call.id] = index
            }
        }

        var resultIndicesByOwner: [Int: [Int]] = [:]
        for (index, message) in messages.enumerated() where message.role == .tool {
            if let callID = message.toolCallID, let owner = ownerByCallID[callID] {
                resultIndicesByOwner[owner, default: []].append(index)
            }
        }

        // 差分数组标记每组 low+1...high；从这些位置切开必然留下半组。
        var difference = [Int](repeating: 0, count: count + 2)
        for (owner, results) in resultIndicesByOwner {
            let indices = [owner] + results
            guard let low = indices.min(), let high = indices.max(), high > low else { continue }
            difference[low + 1] += 1
            difference[high + 1] -= 1
        }

        var forbidden = [Bool](repeating: false, count: count + 1)
        var active = 0
        for start in 0...count {
            active += difference[start]
            forbidden[start] = active > 0
        }
        return forbidden
    }

    private static func nearestSafeStart(to desired: Int, forbidden: [Bool]) -> Int {
        let count = forbidden.count - 1
        var start = min(count, max(0, desired))
        // 显式尾巴优先向前扩展，尽量保留调用组和最近原文；0 始终是安全边界。
        while start > 0 && forbidden[start] {
            start -= 1
        }
        return start
    }

    private static func suffixCharacterCounts(_ messages: [AgentMessage]) -> [Int] {
        var suffix = [Int](repeating: 0, count: messages.count + 1)
        for index in stride(from: messages.count - 1, through: 0, by: -1) {
            suffix[index] = suffix[index + 1] + estimatedCharacterCount(of: messages[index])
        }
        return suffix
    }
}
