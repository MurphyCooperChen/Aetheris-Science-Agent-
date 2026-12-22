import Foundation

// MARK: - 审批请求

/// 新循环的工具审批请求（命令执行、文件变更）。
/// Task 5 将接上审批策略档位与审批 UI；Task 4 保证所有写/执行必经此路径。
struct CodexToolApprovalRequest: Equatable {
    var callID: String
    var toolName: String
    var title: String
    var summary: String
    /// 供审批卡展示的完整内容（diff 或命令+沙箱说明）。
    var reviewText: String
    var dangerous: Bool
    var permissionRequest: AgentPermissionRequest?
}

/// 审批回调三态：批准继续、拒绝回填模型、取消中止整个 turn。
typealias CodexToolApprovalHandler = @MainActor (CodexToolApprovalRequest) async -> CodexApprovalDecision

// MARK: - 工具宿主

/// Codex 形态的内置工具宿主（FR-3/FR-4）：
/// - `exec_command` / `write_stdin`：shell 执行与长会话续传（CodexUnifiedExec）；
/// - `apply_patch`：`*** Begin Patch` 结构化补丁，多文件一次性审批后提交；
/// - `read_file` / `list_dir` / `glob` / `grep`：只读取与搜索（复用 AgentWorkspaceTools）。
/// 审批与沙箱（Task 5）：权限矩阵 deny 最优先且不可绕过；CodexApprovalPolicy 决定是否询问；
/// CodexSandboxMode 决定 Seatbelt 三档 profile。所有工具结果按 Codex 形态回填并有界截断。
/// 语义对照 `codex-rs/core/src/tools/handlers/`、`approvals.rs`、`protocol.rs`。
@MainActor
final class CodexToolHost {
    private let rootURL: URL
    private let writeGate: WorkspaceWriteGate?
    private let exec: CodexUnifiedExec
    private let approve: CodexToolApprovalHandler
    private let configuration: CodexApprovalConfiguration
    private let permissionSettings: () -> AgentPermissionSettings
    private let taskGrants: () -> [AgentTaskPermissionGrant]
    private let conversationID: UUID?
    private let prepareAutomaticWrite: ((AgentFileChange) throws -> Void)?
    private let mcp: CodexMCPBridge?
    private let research: CodexResearchBridge?

    private func permissionEffect(forReadPath path: String) -> AgentPermissionEffect {
        AgentPermissionEngine.decision(
            for: AgentPermissionRequest(
                capability: .readFile,
                target: path,
                scopePath: path,
                conversationID: conversationID
            ),
            settings: permissionSettings(),
            taskGrants: taskGrants()
        )
    }

    private var workspace: AgentWorkspaceTools {
        var tools = AgentWorkspaceTools(rootURL: rootURL, writeGate: writeGate)
        // 逐实际文件/目录复核：递归 grep/glob 不能借搜索根的 allow 绕过
        // 子目录 deny；realpath 后的授权路径也一并检查。
        tools.readPathAllowed = { [weak self] path in
            guard let self else { return false }
            if case .deny = self.permissionEffect(forReadPath: path) { return false }
            return true
        }
        return tools
    }

    init(
        rootURL: URL,
        writeGate: WorkspaceWriteGate?,
        configuration: CodexApprovalConfiguration = CodexApprovalConfiguration(),
        permissionSettings: @escaping () -> AgentPermissionSettings = { AgentPermissionSettings() },
        conversationID: UUID? = nil,
        taskGrants: @escaping () -> [AgentTaskPermissionGrant] = { [] },
        prepareAutomaticWrite: ((AgentFileChange) throws -> Void)? = nil,
        mcp: CodexMCPBridge? = nil,
        research: CodexResearchBridge? = nil,
        exec: CodexUnifiedExec = CodexUnifiedExec(),
        approve: @escaping CodexToolApprovalHandler
    ) {
        self.rootURL = rootURL
        self.writeGate = writeGate
        self.configuration = configuration
        self.permissionSettings = permissionSettings
        self.conversationID = conversationID
        self.taskGrants = taskGrants
        self.prepareAutomaticWrite = prepareAutomaticWrite
        self.mcp = mcp
        self.research = research
        self.exec = exec
        self.approve = approve
    }

    deinit {
        exec.killAll()
    }

    // MARK: 工具规格

    /// 暴露给模型的内置工具（Codex 形态 schema，出处见 docs/codex-port-parity.md §4）。
    static var definitions: [CodexToolDefinition] {
        [
            CodexToolDefinition(
                name: "exec_command",
                description: "Runs a shell command, returning output or a session ID for ongoing interaction. cmd must be a single shell command string (for example \"echo hello\"; pipes and redirection are supported). Runs in a workspace sandbox (writes limited to the workspace, network denied) and requires user approval.",
                parameters: json(#"{"type":"object","properties":{"cmd":{"type":"string","description":"Shell command string to execute; do not pass an argv array."},"workdir":{"type":"string","description":"Working directory for the command. Defaults to the workspace root."},"yield_time_ms":{"type":"number","description":"Wait before yielding output. Defaults to 10000 ms; effective range is 250-30000 ms."},"max_output_tokens":{"type":"number","description":"Output token budget. Defaults to 10000 tokens; larger requests may be capped by policy."}},"required":["cmd"],"additionalProperties":false}"#)
            ),
            CodexToolDefinition(
                name: "write_stdin",
                description: "Writes characters to an existing unified exec session and returns recent output.",
                parameters: json(#"{"type":"object","properties":{"session_id":{"type":"number","description":"Identifier of the running unified exec session."},"chars":{"type":"string","description":"Bytes to write to stdin. Defaults to empty, which polls without writing."},"yield_time_ms":{"type":"number","description":"Wait before yielding output. Non-empty writes default to 250 ms and cap at 30000 ms; empty polls wait 5000-300000 ms by default."},"max_output_tokens":{"type":"number","description":"Output token budget. Defaults to 10000 tokens."}},"required":["session_id"],"additionalProperties":false}"#)
            ),
            CodexToolDefinition(
                name: "apply_patch",
                description: "The `apply_patch` tool edits files with a freeform patch: first line '*** Begin Patch', last line '*** End Patch', sections '*** Add File: path' (lines prefixed +), '*** Update File: path' (@@ hunks, optional '*** Move to: newpath'), '*** Delete File: path'. Requires user approval before any change is written.",
                parameters: json(#"{"type":"object","properties":{"patch":{"type":"string","description":"The full freeform patch text."}},"required":["patch"],"additionalProperties":false}"#)
            ),
            CodexToolDefinition(
                name: "read_file",
                description: "读取当前工作区内的 UTF-8 文本文件，按行号分段返回。大文件和二进制文件只返回元数据。",
                parameters: json(#"{"type":"object","properties":{"path":{"type":"string","description":"工作区相对路径，禁止绝对路径和 .."},"start_line":{"type":"integer","minimum":1},"max_lines":{"type":"integer","minimum":1,"maximum":2000}},"required":["path"],"additionalProperties":false}"#)
            ),
            CodexToolDefinition(
                name: "list_dir",
                description: "列出工作区内一个目录的直接内容。不会读取文件内容。",
                parameters: json(#"{"type":"object","properties":{"path":{"type":"string","default":"."}},"required":[],"additionalProperties":false}"#)
            ),
            CodexToolDefinition(
                name: "glob",
                description: "按 * ? 模式查找工作区内文件；可用 path 限定目录。",
                parameters: json(#"{"type":"object","properties":{"pattern":{"type":"string"},"path":{"type":"string","default":"."}},"required":["pattern"],"additionalProperties":false}"#)
            ),
            CodexToolDefinition(
                name: "grep",
                description: "在工作区文本文件中搜索正则表达式，返回 path:line:content。默认最多 200 条。",
                parameters: json(#"{"type":"object","properties":{"pattern":{"type":"string"},"path":{"type":"string","default":"."},"glob":{"type":"string"}},"required":["pattern"],"additionalProperties":false}"#)
            ),
        ]
    }

    private static func json(_ text: String) -> CodexJSONValue {
        (try? JSONDecoder().decode(CodexJSONValue.self, from: Data(text.utf8))) ?? .object([:])
    }

    // MARK: 执行入口

    /// 执行一次工具调用，返回回填给模型的文本。
    /// 工具级失败不抛出，按 Codex `RespondToModel` 语义把错误文本作为结果返回；
    /// 仅审批"取消"（CodexTurnCancelled）向上传播中止 turn。
    func execute(call: CodexToolCall) async throws -> String {
        // MCP 工具（mcp__server__tool）优先分流到桥接层（FR-8）。
        if CodexMCPBridge.isMCPTool(call.name), let mcp {
            return try await runMCPCall(call, bridge: mcp)
        }
        switch call.name {
        case "exec_command":
            return try await runExecCommand(call)
        case "write_stdin":
            return await runWriteStdin(call)
        case "apply_patch":
            return try await runApplyPatch(call)
        case "read_file", "list_dir", "glob", "grep":
            return try await runReadOnly(call)
        default:
            // 科研上层（FR-9）：registry/记忆/画布/子代理；不认识 → Unknown tool。
            if let research, let output = try await research.execute(call: call) {
                return output
            }
            return "Unknown tool: \(call.name)"
        }
    }

    /// 完整工具面：内置 + 科研上层 + MCP 动态发现（MCP 发现失败降级为其余工具面）。
    /// 按 name 去重且内置优先——真实 Responses 上游会以 400
    /// `duplicate function tool name` 拒绝重名工具（桌面走查发现）。
    func toolDefinitions() async -> [CodexToolDefinition] {
        var all = Self.definitions
        if let research {
            all += research.definitions
        }
        if let mcp {
            if let discovered = try? await mcp.discover() {
                all += discovered
            }
        }
        return Self.deduplicated(all)
    }

    /// 名称唯一化（保留首次出现；调用顺序 = 内置 > 科研 > MCP）。
    static func deduplicated(_ definitions: [CodexToolDefinition]) -> [CodexToolDefinition] {
        var seen = Set<String>()
        return definitions.filter { seen.insert($0.name).inserted }
    }

    /// 释放长会话进程（会话切换/界面销毁时调用）。
    func shutdown() {
        exec.killAll()
    }

    // MARK: MCP 调用

    /// MCP 调用链：权限矩阵（mcp capability，deny 最优先）→ 审批档位 → 桥接执行。
    private func runMCPCall(_ call: CodexToolCall, bridge: CodexMCPBridge) async throws -> String {
        let matrix = AgentPermissionEngine.decision(
            for: AgentPermissionRequest(
                capability: .mcp,
                target: call.name,
                toolCallID: call.callID
            ),
            settings: permissionSettings()
        )
        if case .deny(let reason) = matrix {
            return "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
        }
        if configuration.requiresPrompt {
            let request = CodexToolApprovalRequest(
                callID: call.callID,
                toolName: call.name,
                title: "允许调用 MCP 工具？",
                summary: call.name,
                reviewText: """
                MCP 工具：\(call.name)
                参数：\(call.arguments)
                说明：结果将回填给模型继续本轮。
                """,
                dangerous: false
            )
            switch await approve(request) {
            case .approved:
                break
            case .denied:
                return "用户拒绝了此 MCP 调用；未执行。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }
        return await bridge.call(call)
    }

    // MARK: exec_command

    private func runExecCommand(_ call: CodexToolCall) async throws -> String {
        let args = Self.arguments(call.arguments)
        // MiMo 等 Responses 兼容模型会按 Codex 旧版 argv 习惯传 ["echo","hi"]；
        // 统一归一化为 shell 字符串，避免把数组字面量交给 /bin/sh。
        guard let cmd = Self.commandString(args["cmd"]) else {
            return "exec_command failed: missing required string parameter 'cmd' (pass one shell command string)"
        }
        guard cmd.count <= 32_768 else {
            return "exec_command failed: 'cmd' exceeds 32768 characters"
        }
        let workdirRef = (args["workdir"] as? String) ?? "."
        let workdir: URL
        do {
            workdir = try workspace.resolveDirectory(workdirRef, mustExist: true)
        } catch {
            return "exec_command failed: \(error.localizedDescription)"
        }
        let yieldMs = Self.intArg(args["yield_time_ms"], default: 10_000, min: 250, max: 30_000)
        let maxTokens = Self.intArg(args["max_output_tokens"], default: 10_000, min: 1_000, max: 100_000)

        // 1) 三档沙箱 profile（danger 档为 nil；宽根拒绝、不静默降级）。
        let profile: String?
        do {
            profile = try CodexSandbox.profile(mode: configuration.sandboxMode, root: rootURL)
        } catch {
            return "exec_command failed: \(error.localizedDescription)"
        }

        // 2) 权限矩阵（规则层，deny 不可绕过；沿用既有运行时文案）。
        let permissionRequest = AgentPermissionRequest(
            capability: .executeCommand,
            target: cmd,
            scopePath: Self.relativeToRoot(workdir, root: rootURL),
            conversationID: conversationID,
            toolCallID: call.callID,
            isDestructive: !AgentCommandRunner.isReadOnlyShellCommand(cmd),
            isReadOnlyCommand: AgentCommandRunner.isReadOnlyShellCommand(cmd),
            isAutomaticallySafeCommand: AgentCommandRunner.isAutomaticallySafeShellCommand(cmd)
        )
        let matrix = AgentPermissionEngine.decision(
            for: permissionRequest,
            settings: permissionSettings(),
            taskGrants: taskGrants()
        )
        if case .deny(let reason) = matrix {
            return "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
        }

        // 3) Matrix grants and Codex policy both participate. A destructive
        // shell command never inherits read-only/smart auto approval.
        if matrix == .ask && configuration.requiresPrompt {
            let request = CodexToolApprovalRequest(
                callID: call.callID,
                toolName: "exec_command",
                title: "允许执行命令？",
                summary: cmd,
                reviewText: """
                命令（shell）：
                \(cmd)

                工作目录：\(workdirRef)
                沙箱：\(sandboxDescription)（\(configuration.policy.rawValue)）
                输出预算：\(maxTokens) tokens
                """,
                dangerous: matrix == .ask && !AgentCommandRunner.isReadOnlyShellCommand(cmd),
                permissionRequest: permissionRequest
            )
            switch await approve(request) {
            case .approved:
                break
            case .denied:
                return "用户拒绝执行该命令；命令未运行。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }

        let outcome = await exec.start(
            cmd: cmd,
            workdir: workdir,
            profile: profile,
            shell: "/bin/sh",
            yieldTimeMs: yieldMs,
            maxOutputTokens: maxTokens
        )
        return bounded(formatExec(outcome), toolName: "exec_command")
    }

    // MARK: write_stdin

    private func runWriteStdin(_ call: CodexToolCall) async -> String {
        let args = Self.arguments(call.arguments)
        guard let sessionID = Self.numberArg(args["session_id"]) else {
            return "write_stdin failed: missing required parameter 'session_id'"
        }
        let chars = (args["chars"] as? String) ?? ""
        let yieldMs = Self.intArg(args["yield_time_ms"], default: 0, min: 0, max: 300_000)
        guard let outcome = await exec.write(sessionID: sessionID, chars: chars, yieldTimeMs: yieldMs) else {
            return "write_stdin failed: session \(sessionID) not found or expired"
        }
        return bounded(formatExec(outcome), toolName: "write_stdin")
    }

    // MARK: apply_patch

    private func runApplyPatch(_ call: CodexToolCall) async throws -> String {
        let args = Self.arguments(call.arguments)
        guard let patch = args["patch"] as? String, !patch.isEmpty else {
            return "apply_patch failed: missing required string parameter 'patch'"
        }

        // 1) 解析与构造全部变更；任何一步失败都不落盘。
        let operations: [CodexPatchParser.Operation]
        let proposals: [AgentWorkspaceToolProposal]
        do {
            operations = try CodexPatchParser.parse(patch)
            proposals = try buildProposals(operations: operations, callID: call.callID)
        } catch {
            return error.localizedDescription
        }

        // 2) read-only 档：沙箱层拒写（对照 s2 readonly-write-denied），不经审批、零写入。
        if configuration.sandboxMode == .readOnly {
            return "sandbox denied: file-write is not permitted under the read-only sandbox; no changes were written."
        }

        // 3) 权限矩阵（规则层，任一目标 deny 即整份补丁拒绝，不可绕过）。
        let changes = proposals.compactMap { proposal -> AgentFileChange? in
            if case .fileChange(let change) = proposal.kind { return change }
            return nil
        }
        var permissionEffects: [AgentPermissionEffect] = []
        for change in changes {
            let request = AgentPermissionRequest(
                capability: .writeFile,
                target: change.relativePath,
                scopePath: change.relativePath,
                conversationID: conversationID,
                toolCallID: call.callID,
                isDestructive: change.operation == .delete,
                modifiesExistingFile: change.operation == .update,
                isBulkMutation: changes.count > 1 || AgentPermissionEngine.isLargeWrite(change)
            )
            let matrix = AgentPermissionEngine.decision(
                for: request,
                settings: permissionSettings(),
                taskGrants: taskGrants()
            )
            if case .deny(let reason) = matrix {
                return "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
            }
            permissionEffects.append(matrix)
        }
        let patchDangerous = proposals.contains(where: \.dangerous) || changes.contains { $0.operation == .delete }
        let automaticallyAllowed = permissionEffects.allSatisfy { $0 == .allowWithoutPrompt } && !patchDangerous
        if automaticallyAllowed {
            for change in changes where change.operation == .update {
                do {
                    try prepareAutomaticWrite?(change)
                } catch {
                    // Snapshot failure degrades to a normal prompt below.
                    return "自动修改前的快照不可用，已停止自动执行：\(error.localizedDescription)"
                }
            }
        }

        // 4) 单次审批覆盖整份补丁（多文件原子批准/拒绝；never 档不询问）。
        if configuration.requiresPrompt && !automaticallyAllowed {
            let request = CodexToolApprovalRequest(
                callID: call.callID,
                toolName: "apply_patch",
                title: proposals.count > 1 ? "允许应用 \(proposals.count) 处文件变更？" : "允许应用文件变更？",
                summary: proposals.map(\.summary).joined(separator: "；"),
                reviewText: "沙箱：\(sandboxDescription)（\(configuration.policy.rawValue)）\n\n"
                    + proposals.map(\.reviewText).joined(separator: "\n\n———\n\n"),
                dangerous: patchDangerous,
                permissionRequest: changes.first.map { change in
                    AgentPermissionRequest(
                        capability: .writeFile,
                        target: change.relativePath,
                        scopePath: change.relativePath,
                        conversationID: conversationID,
                        toolCallID: call.callID,
                        isDestructive: change.operation == .delete,
                        modifiesExistingFile: change.operation == .update,
                        isBulkMutation: changes.count > 1 || AgentPermissionEngine.isLargeWrite(change)
                    )
                }
            )
            switch await approve(request) {
            case .approved:
                break
            case .denied:
                return "用户拒绝了此操作；未做任何更改。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }

        // 5) 逐个提交（commit 前重哈希校验，防审批后外部改动）。
        var applied: [(letter: Character, path: String)] = []
        for proposal in proposals {
            guard case .fileChange(let change) = proposal.kind else { continue }
            do {
                _ = try workspace.commit(change, approvalID: UUID())
            } catch {
                let done = applied.map { "\($0.0) \($0.path)" }.joined(separator: "\n")
                let prefix = done.isEmpty ? "" : "Success. Updated the following files:\n\(done)\n"
                return prefix + "apply_patch failed at \(change.relativePath): \(error.localizedDescription)"
            }
            switch change.operation {
            case .create: applied.append(("A", change.relativePath))
            case .update: applied.append(("M", change.relativePath))
            case .delete: applied.append(("D", change.relativePath))
            }
        }
        let lines = applied.map { "\($0.0) \($0.path)" }
        return bounded(
            "Success. Updated the following files:\n" + lines.joined(separator: "\n"),
            toolName: "apply_patch"
        )
    }

    /// 解析结果 → 工作区变更提案（含路径护栏与 diff 构造）。构造阶段零写入。
    private func buildProposals(
        operations: [CodexPatchParser.Operation],
        callID: String
    ) throws -> [AgentWorkspaceToolProposal] {
        var proposals: [AgentWorkspaceToolProposal] = []
        for operation in operations {
            let path = Self.normalizePatchPath(operation.path)
            switch operation.kind {
            case .add:
                let content = operation.body.isEmpty ? "" : operation.body.joined(separator: "\n") + "\n"
                let proposal = try workspace.proposeWrite(path: path, content: content, callID: callID)
                if case .fileChange(let change) = proposal.kind, change.operation == .update {
                    throw ResearchToolError.invalidArguments("Cannot add file, path already exists: \(path)")
                }
                proposals.append(proposal)
            case .delete:
                proposals.append(try workspace.proposeDelete(path: path, callID: callID))
            case .update:
                let body = operation.body.joined(separator: "\n")
                if let moveTo = operation.moveTo {
                    // Move：读出旧内容（proposeDelete 的 before 即原文），套用 hunk 后写新路径、删旧路径。
                    let readBack = try workspace.proposeDelete(path: path, callID: callID)
                    guard case .fileChange(let oldChange) = readBack.kind else {
                        throw ResearchToolError.invalidArguments("Cannot read file for move: \(path)")
                    }
                    let after: String
                    if body.contains("@@") {
                        after = try UnifiedPatchApplier.apply(body, to: oldChange.before, path: path)
                    } else {
                        after = oldChange.before
                    }
                    let target = Self.normalizePatchPath(moveTo)
                    let write = try workspace.proposeWrite(path: target, content: after, callID: callID)
                    if case .fileChange(let change) = write.kind, change.operation == .update {
                        throw ResearchToolError.invalidArguments("Cannot move onto an existing file: \(target)")
                    }
                    proposals.append(write)
                    proposals.append(try workspace.proposeDelete(path: path, callID: callID))
                } else {
                    proposals.append(try workspace.proposePatch(path: path, patch: body, callID: callID))
                }
            }
        }
        return proposals
    }

    // MARK: 只读工具

    private func runReadOnly(_ call: CodexToolCall) async throws -> String {
        let args = Self.arguments(call.arguments)
        // 内置读取也必须经过权限矩阵：readFile=deny 时不得读取（第三轮 review P1-A）。
        // glob/grep 的 path 是搜索目录；read_file 的 path 是目标文件。
        let target = (args["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "."
        let readRequest = AgentPermissionRequest(
            capability: .readFile,
            target: target,
            scopePath: target,
            conversationID: conversationID,
            toolCallID: call.callID
        )
        let matrix = AgentPermissionEngine.decision(
            for: readRequest,
            settings: permissionSettings(),
            taskGrants: taskGrants()
        )
        if case .deny(let reason) = matrix {
            return "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
        }
        if configuration.requiresPrompt {
            // 递归搜索可能包含 ask 子目录：先盘点实际范围，合并成一次审批；
            // deny 子树仍由 workspace.readPathAllowed 逐路径过滤。
            let ws = workspace
            var paths: [String] = []
            // 根路径与 realpath 目标都要判：经 symlink 指向 ask/deny 子目录时，
            // 不能只看链接本身的逻辑路径。
            let itemIsDirectory = call.name != "read_file"
            if let authPaths = try? ws.authorizationPathsForItem(
                reference: target, isDirectory: itemIsDirectory
            ) {
                for path in authPaths where self.permissionEffect(forReadPath: path) == .ask {
                    paths.append(path)
                }
            }
            if matrix == .ask {
                paths.append(target)
            } else if ["glob", "grep", "list_dir"].contains(call.name) {
                let plan = try? ws.readAccessPlan(directoryReference: target) { [weak self] path in
                    self?.permissionEffect(forReadPath: path) ?? .deny("runtime released")
                }
                paths.append(contentsOf: plan?.askPaths ?? [])
            }
            paths = Array(Set(paths)).sorted { $0.count < $1.count }
            if !paths.isEmpty {
                let scope = paths.prefix(12).joined(separator: "\n")
                let request = CodexToolApprovalRequest(
                    callID: call.callID,
                    toolName: call.name,
                    title: "允许读取工作区内容？",
                    summary: paths.count == 1 ? paths[0] : "\(paths.count) 个需确认的目录",
                    reviewText: "工具：\(call.name)\n搜索根：\(target)\n需确认范围：\n\(scope)\(paths.count > 12 ? "\n…" : "")\n参数：\(call.arguments)",
                    dangerous: false,
                    permissionRequest: readRequest
                )
                switch await approve(request) {
                case .approved:
                    break
                case .denied:
                    return "用户拒绝了此次读取；未读取文件内容。"
                case .cancelled:
                    throw CodexTurnCancelled()
                }
            }
        }
        let ws = workspace
        do {
            let text: String
            switch call.name {
            case "read_file": text = try ws.readFile(arguments: args)
            case "list_dir": text = try ws.listDirectory(arguments: args)
            case "glob": text = try ws.glob(arguments: args)
            default: text = try ws.grep(arguments: args)
            }
            return bounded(text, toolName: call.name)
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: 输出格式化

    /// Codex `ExecCommandToolOutput.response_header` 形态（core/src/tools/context.rs）。
    private func formatExec(_ outcome: CodexUnifiedExec.Outcome) -> String {
        switch outcome {
        case .finished(let result):
            var header = String(format: "Wall time: %.4f seconds", result.wallTime)
            header += "\nProcess exited with code \(result.exitCode)"
            header += "\nOutput:"
            var output = result.output
            if let timeoutMs = result.timeoutMs {
                output = "command timed out after \(timeoutMs) milliseconds\n" + output
            }
            if result.cancelled {
                output = "command cancelled\n" + output
            }
            return header + "\n" + output
        case .running(let sessionID, let output, let wallTime):
            let header = """
            Wall time: \(String(format: "%.4f", wallTime)) seconds
            Process running with session ID \(sessionID)
            Output:
            """
            return header + "\n" + output
        }
    }

    private func bounded(_ text: String, toolName: String) -> String {
        let limit = AgentToolCatalog.resultLimit(for: toolName)
        return AgentObservationBudget.clip(text, limit: limit, toolName: toolName).text
    }

    // MARK: 沙箱与权限矩阵辅助

    /// 审批卡上展示的沙箱档位说明。
    private var sandboxDescription: String {
        CodexSandbox.describe(configuration.sandboxMode)
    }

    /// 工作目录的 workspace 相对路径（权限矩阵 scope 规则用；根目录为 ""）。
    private static func relativeToRoot(_ url: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == rootPath { return "" }
        if path.hasPrefix(rootPath + "/") { return String(path.dropFirst(rootPath.count + 1)) }
        return ""
    }

    // MARK: 参数工具

    private static func arguments(_ raw: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
    }

    /// 接受字符串命令；第三方模型若传 argv 数组，则按 shell 引用规则拼回单条命令。
    /// 每个 argv 元素都单引号转义，避免参数中的空格/引号改变语义。
    static func commandString(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let argv = value as? [Any], !argv.isEmpty else { return nil }
        let parts = argv.compactMap { $0 as? String }
        guard parts.count == argv.count else { return nil }
        let joined = parts.map { part -> String in
            if part.isEmpty { return "''" }
            if part.allSatisfy({ $0.isLetter || $0.isNumber || "/._-:=@%+,".contains($0) }) {
                return part
            }
            return "'" + part.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
    }

    private static func numberArg(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func intArg(_ value: Any?, default defaultValue: Int, min lower: Int, max upper: Int) -> Int {
        guard let number = numberArg(value) else { return defaultValue }
        return Swift.min(Swift.max(number, lower), upper)
    }

    /// Codex 补丁路径是 cwd 相对路径；规范掉 `./` 前缀后交给工作区护栏校验。
    private static func normalizePatchPath(_ path: String) -> String {
        var normalized = path
        while normalized.hasPrefix("./") {
            normalized = String(normalized.dropFirst(2))
        }
        return normalized
    }

}
