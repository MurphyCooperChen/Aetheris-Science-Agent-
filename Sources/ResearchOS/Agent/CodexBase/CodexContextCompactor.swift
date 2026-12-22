import Foundation

// MARK: - 上下文压缩（FR-6）

/// auto compact（对照 `codex-rs`）：
/// - 阈值：`autoCompactTokenLimit` 缺省 = context_window 的 90%（`(window*9)/10`），
///   配置值 clamp 到 90%（`protocol/src/openai_models.rs` L587-598）；
/// - 触发时机：turn 循环内 post-step 检查（`core/src/session/turn.rs` L807 token_limit_reached）；
/// - 失败降级：摘要生成失败 → 保留原上下文继续（compact.rs PostTurn 失败静默 / AgentCompaction.shouldDisableAfterFailure 同义）；
/// - 保留：developer 头部（提示/AGENTS/环境）永不压缩；尾部保留 recentTailTokenBudget
///   （对照 compact_remote_v2.rs RETAINED_MESSAGE_TOKEN_BUDGET 的保留预算语义）。
struct CodexContextCompactor: Equatable {
    struct Configuration: Equatable {
        var contextWindowTokens: Int
        /// 显式配置的压缩阈值；nil 时按 90% 派生。
        var autoCompactTokenLimit: Int?
        var charsPerToken: Int
        var recentTailTokenBudget: Int

        init(
            contextWindowTokens: Int = AgentCompactionPolicy.defaultContextWindowTokens,
            autoCompactTokenLimit: Int? = nil,
            charsPerToken: Int = AgentCompactionPolicy.defaultCharsPerToken,
            recentTailTokenBudget: Int = AgentCompactionPolicy.defaultRecentTailTokenBudget
        ) {
            self.contextWindowTokens = max(1, contextWindowTokens)
            self.autoCompactTokenLimit = autoCompactTokenLimit
            self.charsPerToken = max(1, charsPerToken)
            self.recentTailTokenBudget = max(0, recentTailTokenBudget)
        }
    }

    var configuration: Configuration

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// 生效阈值：min(配置值, context_window * 9/10)。
    var tokenLimit: Int {
        let derived = (configuration.contextWindowTokens * 9) / 10
        guard let configured = configuration.autoCompactTokenLimit, configured > 0 else {
            return derived
        }
        return min(configured, derived)
    }

    /// 以 JSON 序列化字符数估算 token（charsPerToken 口径与 AgentCompactionPolicy 一致）。
    func estimateTokens(_ input: [CodexResponseInputItem]) -> Int {
        guard let data = try? JSONEncoder().encode(input) else { return 0 }
        return data.count / configuration.charsPerToken
    }

    func shouldCompact(estimatedTokens: Int) -> Bool {
        estimatedTokens >= tokenLimit
    }

    /// 压缩：头部 developer 注入项保留；尾部按 recentTail 字符预算保留（至少一项）；
    /// 中间替换为一条摘要 user message。无可压缩中间项时返回原样（调用方记 no-reduction）。
    func compact(input: [CodexResponseInputItem], summary: String) -> [CodexResponseInputItem] {
        // 头部：连续 developer role（提示/AGENTS/环境注入）永不压缩。
        var headEnd = 0
        while headEnd < input.count,
              case .message(let message) = input[headEnd],
              message.role == "developer" {
            headEnd += 1
        }
        guard headEnd < input.count else { return input }

        // 尾部：从末尾向前累计，直到超过保留预算（首项强制保留，防止空尾）。
        let tailBudget = configuration.recentTailTokenBudget * configuration.charsPerToken
        var tailStart = input.count
        var tailChars = 0
        while tailStart > headEnd {
            let size = encodedSize(input[tailStart - 1])
            if tailChars + size > tailBudget, tailStart < input.count { break }
            tailChars += size
            tailStart -= 1
        }
        guard tailStart > headEnd else { return input }

        // 配对保护：function_call 与其 function_call_output 不得被压缩边界拆开——
        // 保留区内的回填若其 call 落在压缩区，把 call 提升进保留区（预算软约束、配对硬约束）。
        while let callIndex = pairedCallInMiddle(headEnd: headEnd, tailStart: tailStart, input: input) {
            tailStart = callIndex
        }
        guard tailStart > headEnd else { return input }

        let summaryText = """
        [上下文自动压缩] 以下是较早对话的摘要（原始约 \(estimateTokens(input)) tokens，已按阈值 \(tokenLimit) 压缩）：
        \(summary)
        """
        let summaryItem = CodexResponseInputItem.message(CodexInputMessage(
            role: "user",
            content: [CodexInputContent(type: "input_text", text: summaryText)]
        ))
        return Array(input[0..<headEnd]) + [summaryItem] + Array(input[tailStart...])
    }

    private func encodedSize(_ item: CodexResponseInputItem) -> Int {
        (try? JSONEncoder().encode(item))?.count ?? 0
    }

    /// 保留区首个 function_call_output 所对应的 function_call 若位于压缩区，返回其下标。
    private func pairedCallInMiddle(
        headEnd: Int,
        tailStart: Int,
        input: [CodexResponseInputItem]
    ) -> Int? {
        for index in tailStart..<input.count {
            guard case .functionCallOutput(let fill) = input[index] else { continue }
            if let callIndex = (headEnd..<tailStart).first(where: {
                guard case .functionCall(let call) = input[$0] else { return false }
                return call.callID == fill.callID
            }) {
                return callIndex
            }
        }
        return nil
    }
}
