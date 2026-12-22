import Foundation

enum AgentSubagentRole: String, Codable, CaseIterable, Identifiable {
    case fileExplorer = "file_explorer"
    case literatureResearcher = "literature_researcher"
    case dataAnalyst = "data_analyst"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .fileExplorer: "文件探索员"
        case .literatureResearcher: "文献检索员"
        case .dataAnalyst: "数据分析员"
        }
    }

    var systemPrompt: String {
        switch self {
        case .fileExplorer:
            "你是 Aetheris 的文件探索子代理。只做只读检索与阅读，返回文件路径、关键发现和仍未确认的位置；不要修改文件、执行命令或访问工作区外路径。"
        case .literatureResearcher:
            "你是 Aetheris 的文献检索子代理。只使用已授权的文献工具，区分题录与全文证据，保留真实 DOI/页码；网络检索、下载或写入必须由主会话请求用户批准，不得编造来源。"
        case .dataAnalyst:
            "你是 Aetheris 的数据分析子代理。只分析已授权数据集，说明样本数、统计口径、缺失与局限；代码执行必须经过主会话审批和沙箱，不得修改原始数据。"
        }
    }

    var allowedTools: Set<String> {
        switch self {
        case .fileExplorer:
            ["read_file", "list_dir", "glob", "grep", "canvas_describe", "canvas_read_node"]
        case .literatureResearcher:
            ["list_project_resources", "read_paper", "read_project_notes", "search_literature"]
        case .dataAnalyst:
            ["list_project_resources", "read_dataset_summary", "analyze_dataset", "read_file"]
        }
    }

    var defaultBudget: AgentSubagentBudget {
        AgentSubagentBudget(maxTurns: 8, maxToolCalls: 12, timeoutSeconds: 180, maxSummaryCharacters: 4_000)
    }
}

struct AgentSubagentBudget: Codable, Equatable {
    var maxTurns: Int
    var maxToolCalls: Int
    var timeoutSeconds: TimeInterval
    var maxSummaryCharacters: Int

    init(maxTurns: Int = 8, maxToolCalls: Int = 12, timeoutSeconds: TimeInterval = 180, maxSummaryCharacters: Int = 4_000) {
        self.maxTurns = max(1, min(20, maxTurns))
        self.maxToolCalls = max(1, min(40, maxToolCalls))
        self.timeoutSeconds = max(5, min(600, timeoutSeconds))
        self.maxSummaryCharacters = max(500, min(12_000, maxSummaryCharacters))
    }
}

struct AgentSubagentRequest: Codable, Equatable {
    var role: AgentSubagentRole
    var objective: String
    var contextDigest: String
    var deliverableFormat: String
    var allowedPaths: [String]
    var budget: AgentSubagentBudget
    /// 只有用户明确要求并行/委派，或父计划包含该节点时才为 true。
    var explicitlyRequested: Bool

    init(role: AgentSubagentRole, objective: String, contextDigest: String = "", deliverableFormat: String = "摘要 + 证据 + 产物引用", allowedPaths: [String] = [], budget: AgentSubagentBudget? = nil, explicitlyRequested: Bool = false) {
        self.role = role
        self.objective = objective
        self.contextDigest = String(contextDigest.prefix(8_000))
        self.deliverableFormat = deliverableFormat
        self.allowedPaths = allowedPaths
        self.budget = budget ?? role.defaultBudget
        self.explicitlyRequested = explicitlyRequested
    }

    func validationError() -> String? {
        let objective = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...4_000).contains(objective.count) else { return "子代理任务必须为 2–4000 字符" }
        guard !deliverableFormat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "必须指定输出格式"
        }
        guard allowedPaths.count <= 32, allowedPaths.allSatisfy({ path in
            !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
        }) else { return "allowedPaths 只能是最多 32 个工作区内相对路径" }
        return nil
    }
}

struct AgentSubagentResult: Codable, Equatable {
    enum Status: String, Codable { case ok, partial, failed, budgetExceeded, denied, timedOut, cancelled }

    var status: Status
    var summaryMarkdown: String
    var findings: [Finding]
    var artifactPaths: [String]
    var toolCallCount: Int
    var duration: TimeInterval
    var errorMessage: String?
    /// Machine-readable interruption cause, e.g. timedOut/budget_exceeded.
    var stopReason: String? = nil

    struct Finding: Codable, Equatable {
        var claim: String
        var source: String?
    }

    init(
        status: Status,
        summaryMarkdown: String,
        findings: [Finding],
        artifactPaths: [String],
        toolCallCount: Int,
        duration: TimeInterval,
        errorMessage: String? = nil,
        stopReason: String? = nil
    ) {
        self.status = status
        self.summaryMarkdown = summaryMarkdown
        self.findings = findings
        self.artifactPaths = artifactPaths
        self.toolCallCount = toolCallCount
        self.duration = duration
        self.errorMessage = errorMessage
        self.stopReason = stopReason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(Status.self, forKey: .status)
        summaryMarkdown = try c.decodeIfPresent(String.self, forKey: .summaryMarkdown) ?? ""
        findings = try c.decodeIfPresent([Finding].self, forKey: .findings) ?? []
        artifactPaths = try c.decodeIfPresent([String].self, forKey: .artifactPaths) ?? []
        toolCallCount = try c.decodeIfPresent(Int.self, forKey: .toolCallCount) ?? 0
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        stopReason = try c.decodeIfPresent(String.self, forKey: .stopReason)
    }

    /// 父上下文只允许接收有界摘要，不接收子代理完整工具轨迹。
    func parentMessage() -> String {
        let clipped = String(summaryMarkdown.prefix(4_000))
        let artifacts = artifactPaths.prefix(20).map { "- \($0)" }.joined(separator: "\n")
        return """
        子代理结果（\(status.rawValue)，\(toolCallCount) 次工具调用，\(Int(duration)) 秒）：
        \(clipped)
        \(artifacts.isEmpty ? "" : "\n产物引用（需主代理重新核验，不要假设已读全文）：\n\(artifacts)")
        \(errorMessage.map { "\n未完成原因：\($0)" } ?? "")
        """
    }
}

enum AgentSubagentOutputParser {
    static func parse(_ text: String, status: AgentSubagentResult.Status = .ok, toolCallCount: Int = 0, duration: TimeInterval = 0) -> AgentSubagentResult {
        if let data = extractJSON(text)?.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let summary = object["summary_md"] as? String ?? object["summary"] as? String ?? ""
            let rawFindings = object["findings"] as? [[String: Any]] ?? []
            let findings = rawFindings.compactMap { item -> AgentSubagentResult.Finding? in
                guard let claim = item["claim"] as? String else { return nil }
                return .init(claim: claim, source: item["source"] as? String)
            }
            let artifacts = object["artifacts"] as? [String] ?? object["artifact_paths"] as? [String] ?? []
            let resolvedStatus = (object["status"] as? String).flatMap(AgentSubagentResult.Status.init(rawValue:)) ?? status
            return AgentSubagentResult(
                status: resolvedStatus, summaryMarkdown: summary, findings: findings,
                artifactPaths: artifacts, toolCallCount: toolCallCount, duration: duration,
                errorMessage: object["error"] as? String
            )
        }
        return AgentSubagentResult(
            status: status, summaryMarkdown: text, findings: [], artifactPaths: [],
            toolCallCount: toolCallCount, duration: duration, errorMessage: nil
        )
    }

    private static func extractJSON(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return String(text[start...end])
    }
}

enum AgentSubagentPathGuard {
    /// Validates the actual directory/file target with realpath, not a
    /// syntactic prefix. Search tools default to ".", so an allow-list also
    /// constrains an omitted path instead of permitting the whole workspace.
    static func validate(
        toolName: String,
        argumentsJSON: String,
        allowedPaths: [String],
        workspaceRoot: URL
    ) throws {
        guard !allowedPaths.isEmpty else { return }
        guard ["read_file", "list_dir", "glob", "grep"].contains(toolName) else { return }
        let arguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let requested = arguments["path"] as? String ?? "."
        let root = workspaceRoot.standardizedFileURL
        let candidate = URL(fileURLWithPath: requested, relativeTo: root).standardizedFileURL
        let rootPath = try canonical(root.path)
        let candidatePath = try canonicalTarget(candidate.path)
        guard isContained(candidatePath, in: rootPath) else {
            throw AgentSubagentRunnerError.denied("路径越出当前工作区：\(requested)")
        }
        let allowedRoots = try allowedPaths.map { relative -> String in
            let url = URL(fileURLWithPath: relative, relativeTo: root).standardizedFileURL
            let path = try canonical(url.path)
            guard isContained(path, in: rootPath) else {
                throw AgentSubagentRunnerError.denied("子代理授权目录无效：\(relative)")
            }
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                throw AgentSubagentRunnerError.denied("子代理授权目录不存在或不是目录：\(relative)")
            }
            return path
        }
        guard allowedRoots.contains(where: { isContained(candidatePath, in: $0) }) else {
            throw AgentSubagentRunnerError.denied("路径不在子代理授权目录内：\(requested)")
        }
    }

    private static func canonical(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else {
            throw AgentSubagentRunnerError.denied("无法核验子代理路径：\(path)")
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func canonicalTarget(_ path: String) throws -> String {
        do { return try canonical(path) }
        catch {
            // A missing leaf is not a read leak: the underlying workspace tool
            // rejects it. Resolve the nearest existing ancestor so a symlinked
            // parent cannot hide the eventual target from this guard.
            let ns = path as NSString
            let parent = ns.deletingLastPathComponent
            guard parent != path else { throw error }
            let resolvedParent = try canonicalTarget(parent)
            return (resolvedParent as NSString).appendingPathComponent(ns.lastPathComponent)
        }
    }

    private static func isContained(_ path: String, in root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
}

enum AgentSubagentCostGate {
    /// 防止为琐事启动高成本上下文。调用方必须先估算任务是否可并行/是否会产生大输出。
    static func shouldStart(request: AgentSubagentRequest, estimatedOutputTokens: Int, independentParallelWork: Bool, highValue: Bool) -> Bool {
        guard request.explicitlyRequested || highValue || independentParallelWork else { return false }
        guard estimatedOutputTokens >= 3_000 || independentParallelWork else { return false }
        return request.validationError() == nil
    }
}
