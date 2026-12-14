import Foundation

// MARK: - Capability × scope × decision

enum AgentCapability: String, Codable, CaseIterable, Identifiable {
    case readFile = "read_file"
    case writeFile = "write_file"
    case executeCommand = "execute_command"
    case browser
    case mcp
    case networkOutbound = "network_outbound"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readFile: "读取文件/搜索"
        case .writeFile: "写入/删除文件"
        case .executeCommand: "执行受限命令"
        case .browser: "浏览器操作"
        case .mcp: "MCP 外部工具"
        case .networkOutbound: "外发研究数据/查询"
        }
    }

    var icon: String {
        switch self {
        case .readFile: "doc.text.magnifyingglass"
        case .writeFile: "square.and.pencil"
        case .executeCommand: "terminal"
        case .browser: "globe"
        case .mcp: "puzzlepiece.extension"
        case .networkOutbound: "network"
        }
    }
}

enum AgentPermissionScope: String, Codable, CaseIterable, Identifiable {
    case workspace
    case subdirectory
    case global

    var id: String { rawValue }
    var title: String {
        switch self {
        case .workspace: "当前工作区"
        case .subdirectory: "指定子目录"
        case .global: "全部公开网站"
        }
    }
}

enum AgentPermissionDecision: String, Codable, CaseIterable, Identifiable {
    case allow
    case ask
    case deny

    var id: String { rawValue }
    var title: String {
        switch self {
        case .allow: "允许"
        case .ask: "需要确认"
        case .deny: "禁止"
        }
    }
}

struct AgentPermissionRule: Identifiable, Codable, Equatable {
    var id: UUID
    var capability: AgentCapability
    var scope: AgentPermissionScope
    /// Workspace-relative directory for `.subdirectory`. Empty means invalid
    /// and falls back to `.workspace` for reads / deny for writes.
    var path: String
    var decision: AgentPermissionDecision
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        capability: AgentCapability,
        scope: AgentPermissionScope = .workspace,
        path: String = "",
        decision: AgentPermissionDecision = .ask,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.capability = capability
        self.scope = scope
        self.path = path
        self.decision = decision
        self.updatedAt = updatedAt
    }
}

struct AgentPermissionAuditEvent: Identifiable, Codable, Equatable {
    var id: UUID
    var at: Date
    var capability: AgentCapability
    var decision: AgentPermissionDecision
    var target: String
    var conversationID: UUID?
    var toolCallID: String?
    var approvalID: UUID?
    var reason: String

    init(
        id: UUID = UUID(), at: Date = Date(), capability: AgentCapability,
        decision: AgentPermissionDecision, target: String,
        conversationID: UUID? = nil, toolCallID: String? = nil,
        approvalID: UUID? = nil, reason: String
    ) {
        self.id = id; self.at = at; self.capability = capability
        self.decision = decision; self.target = target
        self.conversationID = conversationID; self.toolCallID = toolCallID
        self.approvalID = approvalID; self.reason = reason
    }
}

struct AgentPermissionSettings: Codable, Equatable {
    var rules: [AgentPermissionRule] = AgentPermissionSettings.defaultRules
    var auditEvents: [AgentPermissionAuditEvent] = []

    static var defaultRules: [AgentPermissionRule] {
        [
            .init(capability: .readFile, decision: .allow),
            .init(capability: .writeFile, decision: .ask),
            .init(capability: .executeCommand, decision: .ask),
            .init(capability: .browser, decision: .ask),
            .init(capability: .mcp, decision: .deny),
            .init(capability: .networkOutbound, decision: .ask)
        ]
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = (try? c.decodeIfPresent([AgentPermissionRule].self, forKey: .rules)) ?? Self.defaultRules
        auditEvents = (try? c.decodeIfPresent([AgentPermissionAuditEvent].self, forKey: .auditEvents)) ?? []
    }
}

struct AgentPermissionRequest: Equatable {
    var capability: AgentCapability
    /// Human-readable audit target. For commands this may be the argv.
    var target: String
    /// Workspace-relative path used by scope rules. Commands use their actual
    /// working directory; nil means that `target` itself is the scope target.
    var scopePath: String?
    var conversationID: UUID?
    var toolCallID: String?
    var isDestructive: Bool = false
    var containsOutboundData: Bool = false
    /// Browser snapshot/scroll/extract. `ask` does not interrupt these passive
    /// observations; deny still blocks them and interactive actions always ask.
    var isPassiveObservation: Bool = false

    init(
        capability: AgentCapability,
        target: String,
        scopePath: String? = nil,
        conversationID: UUID? = nil,
        toolCallID: String? = nil,
        isDestructive: Bool = false,
        containsOutboundData: Bool = false,
        isPassiveObservation: Bool = false
    ) {
        self.capability = capability
        self.target = target
        self.scopePath = scopePath
        self.conversationID = conversationID
        self.toolCallID = toolCallID
        self.isDestructive = isDestructive
        self.containsOutboundData = containsOutboundData
        self.isPassiveObservation = isPassiveObservation
    }
}

enum AgentPermissionEffect: Equatable {
    case allowWithoutPrompt
    case ask
    case deny(String)

    var decision: AgentPermissionDecision {
        switch self {
        case .allowWithoutPrompt: .allow
        case .ask: .ask
        case .deny: .deny
        }
    }
}

enum AgentPermissionEngine {
    /// Writes, commands, MCP and outbound research queries always retain an
    /// explicit human gate under the current product safety contract.
    static func evaluatesWithMandatoryApproval(_ capability: AgentCapability) -> Bool {
        switch capability {
        case .readFile, .browser, .networkOutbound: false
        case .writeFile, .executeCommand, .mcp: true
        }
    }

    static func requiresSecondConfirmation(_ request: AgentPermissionRequest) -> Bool {
        request.isDestructive || request.containsOutboundData
    }

    static func decision(
        for request: AgentPermissionRequest,
        settings: AgentPermissionSettings
    ) -> AgentPermissionEffect {
        let scopeTarget = request.scopePath ?? request.target
        let applicable = settings.rules
            .filter { $0.capability == request.capability }
            .filter { scopeMatches($0, target: scopeTarget, request: request, capability: request.capability) }
            .sorted { lhs, rhs in
                let lhsSpecificity = specificity(lhs)
                let rhsSpecificity = specificity(rhs)
                if lhsSpecificity != rhsSpecificity { return lhsSpecificity > rhsSpecificity }
                if lhs.scope == .subdirectory || rhs.scope == .subdirectory {
                    let lhsDepth = lhs.path.split(separator: "/").count
                    let rhsDepth = rhs.path.split(separator: "/").count
                    if lhsDepth != rhsDepth { return lhsDepth > rhsDepth }
                }
                return decisionPriority(lhs.decision) > decisionPriority(rhs.decision)
            }

        // Longest matching subdirectory wins; at the same path/scope an
        // explicit deny beats ask and allow. An unrelated broader rule must
        // not erase a narrowly authorized directory (or vice versa).
        let hasScopeRules = settings.rules.contains { $0.capability == request.capability }
        let selected = applicable.first ?? (hasScopeRules ? nil : defaultRule(for: request.capability))
        guard let selected else {
            return .deny("没有可用授权规则，默认禁止")
        }
        if selected.scope == .global && request.capability != .browser && request.capability != .networkOutbound {
            return .deny("全局文件/命令作用域未开放；请选择当前工作区或指定子目录")
        }
        if selected.decision == .deny {
            return .deny("权限矩阵禁止 \(selected.capability.title)（\(selected.scope.title)\(selected.path.isEmpty ? "" : " · \(selected.path)")）")
        }
        if selected.decision == .ask || evaluatesWithMandatoryApproval(request.capability) {
            if selected.decision == .ask, request.isPassiveObservation,
               request.capability == .browser, !requiresSecondConfirmation(request) {
                return .allowWithoutPrompt
            }
            return .ask
        }
        if requiresSecondConfirmation(request) {
            return .ask
        }
        return .allowWithoutPrompt
    }

    static func record(
        _ effect: AgentPermissionEffect,
        request: AgentPermissionRequest,
        approvalID: UUID? = nil,
        reason: String,
        settings: inout AgentPermissionSettings
    ) {
        let event = AgentPermissionAuditEvent(
            capability: request.capability,
            decision: effect.decision,
            target: String(request.target.prefix(1_000)),
            conversationID: request.conversationID,
            toolCallID: request.toolCallID,
            approvalID: approvalID,
            reason: reason
        )
        settings.auditEvents.append(event)
        if settings.auditEvents.count > 1_000 {
            settings.auditEvents.removeFirst(settings.auditEvents.count - 1_000)
        }
    }

    static func updateRule(
        capability: AgentCapability,
        scope: AgentPermissionScope,
        path: String,
        decision: AgentPermissionDecision,
        settings: inout AgentPermissionSettings
    ) {
        let normalized = normalizeRelativePath(path)
        if let index = settings.rules.firstIndex(where: {
            $0.capability == capability && $0.scope == scope && $0.path == normalized
        }) {
            settings.rules[index].decision = decision
            settings.rules[index].updatedAt = Date()
        } else {
            settings.rules.append(.init(capability: capability, scope: scope, path: normalized, decision: decision))
        }
    }

    static func normalizeRelativePath(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("./") { value.removeFirst(2) }
        while value.hasSuffix("/") && value != "/" { value.removeLast() }
        if value.isEmpty || value == "." || value == "/" { return "" }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard !value.hasPrefix("/"), !parts.contains(".."), !parts.contains("") else {
            return "__invalid__"
        }
        return value
    }

    private static func scopeMatches(_ rule: AgentPermissionRule, target: String, request: AgentPermissionRequest, capability: AgentCapability) -> Bool {
        switch rule.scope {
        case .global:
            // Global currently means all public websites for browser/network
            // capabilities. It never opens file URLs, filesystem or commands.
            if capability == .browser, target.hasPrefix("file://") { return false }
            return capability == .browser || capability == .networkOutbound
        case .workspace:
            if capability == .browser, target.hasPrefix("file://") || target.isEmpty ||
                target == "about:blank" || target == "browser_snapshot" ||
                target == "browser_scroll" || target == "browser_extract_references" {
                return true
            }
            if capability == .browser || capability == .networkOutbound {
                return researchServiceTarget(target, capability: capability)
            }
            if capability == .mcp { return true }
            guard normalizeRelativePath(rule.path).isEmpty else { return false }
            // Commands carry their working directory in `scopePath` ("." for
            // the workspace root); `target` itself is the executable argv and
            // may legitimately start with /bin, /usr/bin, or /opt/homebrew.
            let normalizedTarget = normalizeRelativePath(target)
            if capability == .executeCommand {
                let workingDirectory = normalizeRelativePath(request.scopePath ?? ".")
                return workingDirectory.isEmpty || workingDirectory != "__invalid__"
            }
            guard !target.hasPrefix("/") else { return false }
            return normalizedTarget != "__invalid__"
        case .subdirectory:
            guard capability == .readFile || capability == .writeFile || capability == .executeCommand else { return false }
            let path = normalizeRelativePath(rule.path)
            guard !path.isEmpty, path != "__invalid__" else { return false }
            let normalizedTarget = normalizeRelativePath(target)
            if capability == .executeCommand {
                let workingDirectory = normalizeRelativePath(request.scopePath ?? ".")
                guard workingDirectory != "__invalid__" else { return false }
                return workingDirectory == path || workingDirectory.hasPrefix(path + "/")
            }
            guard normalizedTarget != "__invalid__", !target.hasPrefix("/") else { return false }
            return normalizedTarget == path || normalizedTarget.hasPrefix(path + "/")
        }
    }

    private static func researchServiceTarget(_ target: String, capability: AgentCapability) -> Bool {
        let host: String
        if let url = URL(string: target), let value = url.host {
            host = value.lowercased()
        } else if let candidate = target.split(separator: " ").first.map(String.init),
                  let url = URL(string: candidate), let value = url.host {
            host = value.lowercased()
        } else if let candidate = target.split(separator: ":").first {
            host = candidate.lowercased()
        } else {
            return false
        }
        switch capability {
        case .networkOutbound:
            return host == "api.crossref.org"
        case .browser:
            return host == "cnki.net" || host.hasSuffix(".cnki.net")
        default:
            return false
        }
    }

    private static func specificity(_ rule: AgentPermissionRule) -> Int {
        switch rule.scope {
        case .subdirectory: 2
        case .workspace: 1
        case .global: 0
        }
    }

    private static func decisionPriority(_ decision: AgentPermissionDecision) -> Int {
        switch decision {
        case .deny: 3
        case .ask: 2
        case .allow: 1
        }
    }

    private static func defaultRule(for capability: AgentCapability) -> AgentPermissionRule? {
        AgentPermissionSettings.defaultRules.first { $0.capability == capability }
    }
}
