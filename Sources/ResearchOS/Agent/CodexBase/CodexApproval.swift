import Foundation

// MARK: - 审批决策

/// 审批卡三态（TR-5.1）：批准继续、拒绝回填模型、取消中止整个 turn。
enum CodexApprovalDecision: Equatable {
    case approved
    case denied
    case cancelled
}

/// 用户在审批卡上选择"取消"：中止本轮 turn（对照 Codex 取消语义）。
/// runner 捕获后向上传播，不回填"工具执行失败"。
struct CodexTurnCancelled: LocalizedError, Equatable {
    var errorDescription: String? { "用户取消了操作，本轮已中止。" }
}

// MARK: - 审批策略档位

/// 对照 `AskForApproval`（codex-rs/protocol/src/protocol.rs L1163）。
enum CodexApprovalPolicy: String, Codable, CaseIterable {
    /// 项目不受信任时总是请求审批（UnlessTrusted）。
    case untrusted
    /// 默认档：受限沙箱下向用户请求审批（OnRequest，alias on-failure）。
    case onRequest = "on-request"
    /// 细粒度审批开关（Granular）。本轮退化为 onRequest 行为，差异见对照表 §5。
    case granular
    /// 从不请求审批，失败直接回给模型（Never）。
    case never
}

/// 对照 `SandboxPolicy`（codex-rs/protocol/src/protocol.rs L1248）。
enum CodexSandboxMode: String, Codable, CaseIterable {
    /// 全局可读、全局禁写、默认禁网络（network_access=false）。
    case readOnly = "read-only"
    /// 写限工作区（含内部 Store 保护路径）、禁网络（network_access=false）。
    case workspaceWrite = "workspace-write"
    /// 无任何限制；与 approvalPolicy=never 组合即 full access。
    case dangerFullAccess = "danger-full-access"
}

/// 新循环的审批与沙箱配置。
struct CodexApprovalConfiguration: Equatable, Codable {
    var policy: CodexApprovalPolicy
    var sandboxMode: CodexSandboxMode

    init(policy: CodexApprovalPolicy = .onRequest, sandboxMode: CodexSandboxMode = .workspaceWrite) {
        self.policy = policy
        self.sandboxMode = sandboxMode
    }

    /// Codex `has_full_access`（protocol/src/environment.rs L177）：
    /// Never + 无沙箱限制 = Full Access。
    var isFullAccess: Bool {
        policy == .never && sandboxMode == .dangerFullAccess
    }

    /// 是否需要向用户请求审批（policy 层；权限矩阵 deny 另行最优先）。
    var requiresPrompt: Bool {
        switch policy {
        case .untrusted, .onRequest, .granular: return true
        case .never: return false
        }
    }
}
