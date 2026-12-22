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
        case .global: "公开网站（可限定域名）"
        }
    }
}

enum AgentTrustMode: String, Codable, CaseIterable, Identifiable {
    case smart
    case manual
    case strict

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: "智能托管"
        case .manual: "逐次确认"
        case .strict: "严格模式"
        }
    }

    var detail: String {
        switch self {
        case .smart: "普通读取、工作区内文本修改和可证明只读的命令自动执行；危险、越界和外发操作仍需确认。"
        case .manual: "沿用原有安全约定：写入、受限命令和 MCP 每次确认；可在审批时选择本任务记住。"
        case .strict: "除页面被动观察外，所有能力在规则判定后仍需确认；拒绝规则继续优先。"
        }
    }
}

enum AgentApprovalRememberScope: String, Codable, Equatable {
    case once
    case task
    case always

    var title: String {
        switch self {
        case .once: "允许一次"
        case .task: "本任务允许"
        case .always: "当前工作区始终允许"
        }
    }
}

struct AgentTaskPermissionGrant: Equatable, Identifiable {
    var conversationID: UUID
    var capability: AgentCapability
    /// Commands: exact command text. Browser/network: canonical host.
    /// Read/write: nil means the whole workspace for this conversation.
    var exactTarget: String?

    var id: String {
        "\(conversationID.uuidString)|\(capability.rawValue)|\(exactTarget ?? "*")"
    }

    var targetTitle: String { exactTarget ?? "当前工作区" }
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
    /// Existing stores predate trust modes and must not silently become less
    /// restrictive. New installations explicitly opt into smart hosting.
    var trustMode: AgentTrustMode

    static var defaultTrustMode: AgentTrustMode { .manual }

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

    init(
        rules: [AgentPermissionRule] = AgentPermissionSettings.defaultRules,
        auditEvents: [AgentPermissionAuditEvent] = [],
        trustMode: AgentTrustMode = .manual
    ) {
        self.rules = rules
        self.auditEvents = auditEvents
        self.trustMode = trustMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = (try? c.decodeIfPresent([AgentPermissionRule].self, forKey: .rules)) ?? Self.defaultRules
        auditEvents = (try? c.decodeIfPresent([AgentPermissionAuditEvent].self, forKey: .auditEvents)) ?? []
        trustMode = (try? c.decodeIfPresent(AgentTrustMode.self, forKey: .trustMode)) ?? Self.defaultTrustMode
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
    /// Existing-file overwrite, move or patch. Smart mode may auto-approve only
    /// ordinary text updates after a recoverable snapshot has been created.
    var modifiesExistingFile: Bool = false
    /// A patch/transaction affecting multiple targets or a large edit always
    /// gets a human gate.
    var isBulkMutation: Bool = false
    /// A command proven to be read-only by its executable and complete argv.
    var isReadOnlyCommand: Bool = false
    /// Narrow metadata-only subset eligible for smart auto-execution without
    /// an exact task grant. Content reads require explicit confirmation.
    var isAutomaticallySafeCommand: Bool = false
    /// Canonical service/host for temporary browser/research grants.
    var serviceTarget: String?

    init(
        capability: AgentCapability,
        target: String,
        scopePath: String? = nil,
        conversationID: UUID? = nil,
        toolCallID: String? = nil,
        isDestructive: Bool = false,
        containsOutboundData: Bool = false,
        isPassiveObservation: Bool = false,
        modifiesExistingFile: Bool = false,
        isBulkMutation: Bool = false,
        isReadOnlyCommand: Bool = false,
        isAutomaticallySafeCommand: Bool = false,
        serviceTarget: String? = nil
    ) {
        self.capability = capability
        self.target = target
        self.scopePath = scopePath
        self.conversationID = conversationID
        self.toolCallID = toolCallID
        self.isDestructive = isDestructive
        self.containsOutboundData = containsOutboundData
        self.isPassiveObservation = isPassiveObservation
        self.modifiesExistingFile = modifiesExistingFile
        self.isBulkMutation = isBulkMutation
        self.isReadOnlyCommand = isReadOnlyCommand
        self.isAutomaticallySafeCommand = isAutomaticallySafeCommand
        self.serviceTarget = serviceTarget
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
    /// MCP always retains an explicit human gate. Writes and commands can be
    /// allowed by an explicit persistent rule or a task-scoped grant; their
    /// destructive/outbound cases still require confirmation separately.
    static func evaluatesWithMandatoryApproval(_ capability: AgentCapability) -> Bool {
        capability == .mcp
    }

    static func canRememberForTask(_ request: AgentPermissionRequest) -> Bool {
        !requiresSecondConfirmation(request) && request.capability != .mcp
    }

    static func taskGrantMatches(_ grant: AgentTaskPermissionGrant, request: AgentPermissionRequest) -> Bool {
        guard grant.conversationID == request.conversationID,
              grant.capability == request.capability,
              canRememberForTask(request) else { return false }
        switch request.capability {
        case .executeCommand:
            // Commands are deliberately exact-match, including argv order.
            return grant.exactTarget == request.target
        case .browser, .networkOutbound:
            // Host grants must never degrade into a whole-web grant when the
            // current URL could not be canonicalized.
            guard let exactTarget = grant.exactTarget,
                  let host = normalizedServiceHost(request.serviceTarget ?? request.target) else { return false }
            return exactTarget == host
        case .readFile, .writeFile:
            return grant.exactTarget == nil
        case .mcp:
            return false
        }
    }

    static func requiresSecondConfirmation(_ request: AgentPermissionRequest) -> Bool {
        request.isDestructive || request.containsOutboundData || request.isBulkMutation || hasOutsideCommandReference(request)
    }

    static func isLargeWrite(_ change: AgentFileChange) -> Bool {
        guard change.operation != .delete else { return true }
        let beforeBytes = change.before.utf8.count
        let afterBytes = change.after.utf8.count
        let changedLines = change.unifiedDiff
            .split(separator: "\n")
            .filter { $0.hasPrefix("+") || $0.hasPrefix("-") }
            .count
        return max(beforeBytes, afterBytes) > 2 * 1024 * 1024
            || afterBytes > 64 * 1_024
            || changedLines > 200
    }

    static func decision(
        for request: AgentPermissionRequest,
        settings: AgentPermissionSettings,
        taskGrants: [AgentTaskPermissionGrant] = []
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
                if lhs.scope == .global || rhs.scope == .global {
                    let lhsHostDepth = lhs.path.isEmpty ? 0 : lhs.path.split(separator: ".").count
                    let rhsHostDepth = rhs.path.isEmpty ? 0 : rhs.path.split(separator: ".").count
                    if lhsHostDepth != rhsHostDepth { return lhsHostDepth > rhsHostDepth }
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
        if let protected = protectedTargetReason(request) {
            return .deny(protected)
        }
        if requiresSecondConfirmation(request) {
            return .ask
        }
        if taskGrants.contains(where: { taskGrantMatches($0, request: request) }) {
            return .allowWithoutPrompt
        }
        if settings.trustMode == .strict {
            return request.isPassiveObservation && request.capability == .browser
                ? .allowWithoutPrompt : .ask
        }
        if selected.decision == .ask || evaluatesWithMandatoryApproval(request.capability) {
            if selected.decision == .ask, request.isPassiveObservation,
               request.capability == .browser, !requiresSecondConfirmation(request) {
                return .allowWithoutPrompt
            }
            if settings.trustMode == .smart, smartAutoAllows(request) {
                return .allowWithoutPrompt
            }
            return .ask
        }
        return .allowWithoutPrompt
    }

    private static func smartAutoAllows(_ request: AgentPermissionRequest) -> Bool {
        guard !request.isBulkMutation else { return false }
        switch request.capability {
        case .readFile:
            return true
        case .writeFile:
            // Existing-file updates require the runtime to have created a
            // recoverable snapshot before execution. Creation is safe because
            // it cannot overwrite prior content; deletes are marked destructive.
            return !request.isDestructive
        case .executeCommand:
            return request.isAutomaticallySafeCommand
        case .browser:
            return request.isPassiveObservation && !request.containsOutboundData
        case .networkOutbound:
            return false
        case .mcp:
            return false
        }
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
        let normalized = scope == .global && (capability == .browser || capability == .networkOutbound)
            ? path.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : normalizeRelativePath(path)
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

    /// Hard exclusions that even an "allow always" rule must not open. These
    /// are intentionally narrower than the workspace's protected resource
    /// stores: ordinary `Papers`/`Datasets` remain usable.
    static func hasProtectedTarget(_ request: AgentPermissionRequest) -> Bool {
        protectedTargetReason(request) != nil
    }

    private static func protectedTargetReason(_ request: AgentPermissionRequest) -> String? {
        switch request.capability {
        case .readFile, .writeFile:
            let target = request.scopePath ?? request.target
            return protectedPathReason(target, executable: false)
        case .executeCommand:
            return protectedPathReason(request.target, executable: true)
        default:
            return nil
        }
    }

    private static func protectedPathReason(_ target: String, executable: Bool) -> String? {
        let rawArguments = target
            .replacingOccurrences(of: "\\", with: "/")
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        let arguments = executable ? Array(rawArguments.dropFirst()) : rawArguments
        let protectedDirectories: Set<String> = [
            ".git", ".labcrew", ".ssh", ".aetheris", "secrets", "clouDSession".lowercased(),
        ]
        let protectedFiles: Set<String> = [
            ".env", "credentials.json", "auth.json", "account-session",
            "cloud-session", "credentials", ".netrc", ".npmrc", ".pypirc",
            ".git-credentials", "id_rsa", "id_ed25519",
        ]
        let rootStateFiles: Set<String> = [
            "workspace.json", "agent-workspace.json", "papers.json", "missions.json",
            "workflows.json", "run-history.json", "recent-workspaces.json",
        ]
        let candidates = arguments.flatMap { $0.split(separator: "=").map(String.init) }
        for argument in candidates where !argument.isEmpty {
            let normalized = argument.lowercased()
            let parts = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.contains(where: { protectedDirectories.contains($0) }) {
                return "密钥、.git、内部 Store 与账号目录属于硬性保护范围，不能通过文件工具或命令访问"
            }
            if let last = parts.last, protectedFiles.contains(last)
                || last.hasPrefix(".env.") || last.hasSuffix(".pem")
                || last.hasSuffix(".p12") || last.hasSuffix(".key") {
                return "检测到密钥、环境变量或账号会话文件；该操作不能自动或长期授权"
            }
            if parts.count == 1, let first = parts.first, rootStateFiles.contains(first) {
                return "Aetheris 内部状态文件只能由版本化 Store 修改，不能通过通用工具或命令访问"
            }
        }
        return nil
    }

    fileprivate static func hasOutsideCommandReference(_ request: AgentPermissionRequest) -> Bool {
        guard request.capability == .executeCommand else { return false }
        let arguments = request.target
            .split(whereSeparator: { $0.isWhitespace })
            .dropFirst()
        return arguments.flatMap { $0.split(separator: "=").map(String.init) }.contains { argument in
            argument.hasPrefix("/") || argument.hasPrefix("~") || argument.contains("..")
        }
    }

    static func normalizedServiceHost(_ target: String) -> String? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let firstToken = trimmed.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? trimmed
        let authority: String
        if let url = URL(string: firstToken), let host = url.host {
            authority = host
        } else {
            var candidate = firstToken
            if let scheme = candidate.range(of: "://") {
                candidate = String(candidate[scheme.upperBound...])
            }
            if let slash = candidate.firstIndex(of: "/") {
                candidate = String(candidate[..<slash])
            }
            if let colon = candidate.firstIndex(of: ":") {
                candidate = String(candidate[..<colon])
            }
            authority = candidate
        }
        let host = authority.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty, host.contains(".") || host == "localhost" else { return nil }
        return host
    }

    private static func scopeMatches(_ rule: AgentPermissionRule, target: String, request: AgentPermissionRequest, capability: AgentCapability) -> Bool {
        switch rule.scope {
        case .global:
            // An empty path means every public website; a non-empty path is a
            // canonical host restriction created by "always allow this site".
            // Neither opens file URLs, filesystem or commands.
            guard capability == .browser || capability == .networkOutbound else { return false }
            if capability == .browser, target.hasPrefix("file://") { return false }
            let host = normalizedServiceHost(request.serviceTarget ?? target)
            let allowedHosts = rule.path.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }.filter { !$0.isEmpty }
            guard !allowedHosts.isEmpty else { return true }
            guard let host else { return false }
            return allowedHosts.contains { allowed in
                allowed == host || host.hasSuffix("." + allowed)
            }
        case .workspace:
            if capability == .browser, target.hasPrefix("file://") || target.isEmpty ||
                target == "about:blank" || target == "browser_snapshot" ||
                target == "browser_scroll" || target == "browser_extract_references" {
                return true
            }
            if capability == .browser || capability == .networkOutbound {
                // Workspace scope remains limited to the built-in research
                // services. User-remembered sites are explicit host rules in
                // global scope, so an unrelated default cannot shadow them.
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
        case .global: rule.path.isEmpty ? 0 : 2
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
