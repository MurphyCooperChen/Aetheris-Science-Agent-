import Foundation

/// 工具的统一执行语义。未登记的工具默认按副作用处理，禁止并行。
struct AgentToolMetadata: Equatable {
    enum Domain: String {
        case research
        case workspace
        case planning
        case browser
        case execution
        case memory
        case canvas
        case subagent
        case mcp
    }

    var name: String
    var domain: Domain
    var isReadOnly: Bool
    var mayRequireApproval: Bool
    var resultCharacterLimit: Int
    var timeout: TimeInterval?

    /// 只有纯查询、无 UI 审批且不修改共享状态的工具才可进入并行批次。
    var canRunInParallel: Bool { isReadOnly && !mayRequireApproval }
}

enum AgentToolCatalog {
    static let defaultResultCharacterLimit = 24_000
    static let compactResultCharacterLimit = 1_600
    static let maximumSearchResults = 50

    private static let entries: [String: AgentToolMetadata] = [
        "list_project_resources": read("list_project_resources", domain: .research),
        "read_project_notes": read("read_project_notes", domain: .research),
        "read_paper": read("read_paper", domain: .research),
        "read_dataset_summary": read("read_dataset_summary", domain: .research),
        "read_file": read("read_file", domain: .workspace),
        "list_dir": read("list_dir", domain: .workspace),
        "glob": read("glob", domain: .workspace),
        "grep": read("grep", domain: .workspace),
        "canvas_describe": read("canvas_describe", domain: .canvas),
        "canvas_read_node": read("canvas_read_node", domain: .canvas),
        "memory_read_topic": read("memory_read_topic", domain: .memory),

        "search_literature": AgentToolMetadata(
            name: "search_literature", domain: .research, isReadOnly: true,
            mayRequireApproval: true, resultCharacterLimit: 24_000, timeout: 60
        ),
        "analyze_dataset": AgentToolMetadata(
            name: "analyze_dataset", domain: .execution, isReadOnly: false,
            mayRequireApproval: true, resultCharacterLimit: 24_000, timeout: 180
        ),
        "chemistry_descriptors": AgentToolMetadata(
            name: "chemistry_descriptors", domain: .execution, isReadOnly: false,
            mayRequireApproval: true, resultCharacterLimit: 12_000, timeout: 60
        ),

        "update_plan": AgentToolMetadata(
            name: "update_plan", domain: .planning, isReadOnly: false,
            mayRequireApproval: false, resultCharacterLimit: 4_000, timeout: nil
        ),
        "write_file": write("write_file"),
        "apply_patch": write("apply_patch"),
        "delete_file": write("delete_file"),
        "exec_command": AgentToolMetadata(
            name: "exec_command", domain: .execution, isReadOnly: false,
            mayRequireApproval: true, resultCharacterLimit: 20_000, timeout: 120
        ),
        "propose_research_note": write("propose_research_note"),
        "propose_memory": write("propose_memory", domain: .memory),
        "canvas_propose": write("canvas_propose", domain: .canvas),
        "spawn_subagent": AgentToolMetadata(
            name: "spawn_subagent", domain: .subagent, isReadOnly: false,
            mayRequireApproval: true, resultCharacterLimit: 12_000, timeout: 300
        ),
    ]

    private static let browserNames = [
        "browser_navigate", "browser_snapshot", "browser_click",
        "browser_type", "browser_scroll", "browser_extract_references",
    ]

    static func metadata(for name: String) -> AgentToolMetadata {
        if let entry = entries[name] { return entry }
        if browserNames.contains(name) {
            return AgentToolMetadata(
                name: name, domain: .browser, isReadOnly: name == "browser_snapshot",
                mayRequireApproval: true, resultCharacterLimit: 20_000, timeout: 120
            )
        }
        if name.hasPrefix("mcp__") {
            return AgentToolMetadata(
                name: name, domain: .mcp, isReadOnly: false,
                mayRequireApproval: true, resultCharacterLimit: 20_000, timeout: 120
            )
        }
        return AgentToolMetadata(
            name: name, domain: .execution, isReadOnly: false,
            mayRequireApproval: true, resultCharacterLimit: defaultResultCharacterLimit,
            timeout: nil
        )
    }

    static func canRunInParallel(_ name: String) -> Bool {
        metadata(for: name).canRunInParallel
    }

    static func resultLimit(for name: String) -> Int {
        metadata(for: name).resultCharacterLimit
    }

    private static func read(_ name: String, domain: AgentToolMetadata.Domain) -> AgentToolMetadata {
        AgentToolMetadata(
            name: name, domain: domain, isReadOnly: true,
            mayRequireApproval: false, resultCharacterLimit: defaultResultCharacterLimit,
            timeout: nil
        )
    }

    private static func write(
        _ name: String,
        domain: AgentToolMetadata.Domain = .workspace
    ) -> AgentToolMetadata {
        AgentToolMetadata(
            name: name, domain: domain, isReadOnly: false,
            mayRequireApproval: true, resultCharacterLimit: defaultResultCharacterLimit,
            timeout: nil
        )
    }
}

enum AgentObservationBudget {
    struct Result: Equatable {
        var text: String
        var wasTruncated: Bool
        var originalCharacters: Int
    }

    /// 在工具结果进入模型前统一兜底。保留开头与末尾，避免错误上下文全被切掉。
    static func clip(_ text: String, limit: Int, toolName: String) -> Result {
        let original = text.count
        let resolvedLimit = max(800, min(limit, 120_000))
        guard original > resolvedLimit else {
            return Result(text: text, wasTruncated: false, originalCharacters: original)
        }
        let marker = "\n\n[工具 \(toolName) 的结果已截断：原文 \(original) 字符，仅保留首尾。请用更具体的查询、分页或 start_line 读取；不要把截断部分当作不存在。]\n\n"
        let available = max(0, resolvedLimit - marker.count)
        let headCount = available * 3 / 4
        let tailCount = available - headCount
        let head = String(text.prefix(headCount))
        let tail = String(text.suffix(tailCount))
        return Result(
            text: head + marker + tail,
            wasTruncated: true,
            originalCharacters: original
        )
    }

    static func emptyState(_ message: String) -> String {
        "[空结果] \(message)。这不是“文件不存在”或“条件为假”的额外结论，除非工具明确说明。"
    }

    static func outOfRange(kind: String, requested: Int, total: Int, unit: String) -> String {
        "[超出范围] 请求的 \(kind) 起点 \(requested) 超出范围；共 \(total) \(unit)。请改用有效范围，不要据此推断没有内容。"
    }
}
