import Foundation

// MARK: - 工具调用

/// 一次模型发起的工具调用（function_call 输出项的强类型视图）。
struct CodexToolCall: Equatable {
    var itemID: String
    var callID: String
    var name: String
    var namespace: String?
    /// 原始 JSON 字符串（与 Responses function_call.arguments 一致）。
    var arguments: String
}

/// 主循环错误。
enum CodexTurnError: LocalizedError, Equatable {
    case maxModelRequestsExceeded(Int)
    /// 模型请求超时（URLSession timeoutInterval 到期）。
    case requestTimedOut

    var errorDescription: String? {
        switch self {
        case .maxModelRequestsExceeded(let count):
            return "本轮达到最多 \(count) 次模型请求，已停止。"
        case .requestTimedOut:
            return "模型请求超时。"
        }
    }
}

/// turn 被 interrupt 中止（对照 Codex `ends_turn_as_interrupted`）：
/// 已完成观察（assistant 文本、工具计数、usage、responseID）保留在 `partial` 中，
/// 调用方据此持久化中断 turn 的终态；未完成的流中增量不计入。
struct CodexTurnInterrupted: Error, Equatable {
    var partial: CodexTurnResult
}

/// 主循环事件（供 UI 渲染与轨迹记录）。
enum CodexTurnEvent: Equatable {
    /// 模型流事件透传（created/delta/item/completed）。
    case model(CodexModelStreamEvent)
    /// 工具调用开始/结束（含回填前的原始输出）。
    case toolStarted(CodexToolCall)
    case toolCompleted(CodexToolCall, output: String)
    /// auto compact 已应用（审计事件，对照 rollout Compacted 记录）。
    case compactionApplied(beforeTokens: Int, afterTokens: Int)
    /// auto compact 失败/无缩减 → 降级保留原上下文继续。
    case compactionFailed(reason: String)
}

/// 一次 run_turn 的结果。
struct CodexTurnResult: Equatable {
    /// 模型全部 assistant 文本（按请求顺序拼接）。
    var text: String
    var toolCallCount: Int
    /// 本次 turn 各模型请求 usage 的合计。
    var usage: CodexResponsesUsage?
    var responseIDs: [String]
    var modelRequestCount: Int
}

// MARK: - Runner

/// run_turn 主循环：请求 → 工具调用 → 结果回填 → 再请求，直到无工具调用收尾。
/// 语义对照 `codex-rs/core/src/session/turn.rs` 的 `run_turn`；
/// - interrupt：取消 → `CodexTurnInterrupted`（保留已完成观察）；
/// - steer：进行中追加输入注入下一次请求，不重启轮（对照 pending input）；
/// - 工具执行由宿主注入（Task 4 接内置工具，Task 8 接 MCP）。
@MainActor
final class CodexTurnRunner {
    typealias ToolExecutor = @MainActor (CodexToolCall) async throws -> String
    /// 压缩摘要生成（注入点：真实模型调用或既有 AgentCompaction 桥接；测试用桩）。
    typealias SummarizeHandler = @MainActor ([CodexResponseInputItem]) async throws -> String

    private let client: CodexResponsesClient
    private let model: String
    private let tools: [CodexToolDefinition]
    private let maxModelRequests: Int
    private let executeTool: ToolExecutor
    private let compactor: CodexContextCompactor?
    private let summarize: SummarizeHandler?
    /// turn 进行中由外部追加的用户输入（steer 队列，MainActor 串行访问）。
    private var pendingSteers: [CodexInputMessage] = []

    init(
        client: CodexResponsesClient,
        model: String,
        tools: [CodexToolDefinition],
        maxModelRequests: Int = 10,
        compactor: CodexContextCompactor? = nil,
        summarize: SummarizeHandler? = nil,
        executeTool: @escaping ToolExecutor
    ) {
        self.client = client
        self.model = model
        self.tools = tools
        self.maxModelRequests = maxModelRequests
        self.compactor = compactor
        self.summarize = summarize
        self.executeTool = executeTool
    }

    /// turn 进行中追加用户输入（对照 Codex steer/pending input）：
    /// 消息注入本 turn 的下一次模型请求，不重启轮、不新建 turn。
    func steer(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingSteers.append(CodexInputMessage(
            role: "user",
            content: [CodexInputContent(type: "input_text", text: trimmed)]
        ))
    }

    /// 执行一轮完整 turn。`initialInput` 通常为开发指令/环境说明/用户消息。
    /// 取消/中断 → `CodexTurnInterrupted`（保留已完成观察）；
    /// 模型请求超时 → `CodexTurnError.requestTimedOut`；
    /// 审批"取消" → `CodexTurnCancelled`。
    func run(
        initialInput: [CodexResponseInputItem],
        onEvent: @escaping @MainActor (CodexTurnEvent) -> Void
    ) async throws -> CodexTurnResult {
        let progress = TurnProgress(input: initialInput)
        do {
            return try await runLoop(progress, onEvent: onEvent)
        } catch let error as CodexTurnInterrupted {
            throw error
        } catch let error as CodexTurnError {
            throw error
        } catch let error as CodexTurnCancelled {
            throw error
        } catch {
            // 取消（含包装型：URLError.cancelled / NSURLErrorDomain）→ 中断，保留已完成观察。
            if Self.isCancellation(error) {
                throw CodexTurnInterrupted(partial: progress.result(interrupted: true))
            }
            if Self.isTimeout(error) {
                throw CodexTurnError.requestTimedOut
            }
            throw error
        }
    }

    private func runLoop(
        _ progress: TurnProgress,
        onEvent: @escaping @MainActor (CodexTurnEvent) -> Void
    ) async throws -> CodexTurnResult {
        while true {
            // steer：把进行中追加的输入注入下一次模型请求（同一轮内）。
            if !pendingSteers.isEmpty {
                progress.input.append(contentsOf: pendingSteers.map { .message($0) })
                pendingSteers.removeAll()
            }
            // post-step auto compact（对照 turn.rs token_limit_reached 的轮内检查）。
            await maybeCompact(progress, onEvent: onEvent)
            progress.requestCount += 1
            guard progress.requestCount <= maxModelRequests else {
                throw CodexTurnError.maxModelRequestsExceeded(maxModelRequests)
            }
            let request = CodexResponsesRequest(
                model: model,
                stream: true,
                input: progress.input,
                tools: tools,
                toolChoice: .string("auto"),
                parallelToolCalls: true,
                store: false
            )
            // 流式 delta 即时累计：取消可能发生在 response.completed 之前，
            // 只有 output_item.done 的终态汇总无法保留已生成文本（TR-10.2 实测）。
            var streamedText = ""
            let result: CodexResponsesStreamResult
            do {
                result = try await client.stream(request) { event in
                    if case .outputTextDelta(let delta) = event {
                        streamedText += delta
                        progress.currentResponseText = streamedText
                    }
                    onEvent(.model(event))
                }
            } catch {
                // currentResponseText 保留到 result(interrupted:) 并入 partial，
                // 避免 catch 与 result 各拼一次。
                throw error
            }
            if let usage = result.usage {
                progress.totalUsage.inputTokens += usage.inputTokens
                progress.totalUsage.outputTokens += usage.outputTokens
                progress.totalUsage.totalTokens += usage.totalTokens
                progress.totalUsage.cachedTokens += usage.cachedTokens
                progress.totalUsage.reasoningTokens += usage.reasoningTokens
                progress.sawUsage = true
            }
            if let responseID = result.responseID {
                progress.responseIDs.append(responseID)
            }

            var calls: [CodexToolCall] = []
            var roundMessageText = ""
            for item in result.outputItems {
                progress.input.append(item)
                switch item {
                case .message(let message) where message.role == "assistant":
                    var messageText = ""
                    for content in message.content where content.type == "output_text" {
                        messageText += content.text ?? ""
                    }
                    roundMessageText += messageText
                case .functionCall(let call):
                    calls.append(CodexToolCall(
                        itemID: call.id,
                        callID: call.callID,
                        name: call.name,
                        namespace: call.namespace,
                        arguments: call.arguments
                    ))
                default:
                    continue
                }
            }

            // 已正常结束的响应：完成消息计入历史文本；只发 delta、没有
            // output_item.done 的收尾响应也补齐，避免上游差异丢回复。
            if !roundMessageText.isEmpty {
                progress.text += roundMessageText
            } else if calls.isEmpty {
                progress.text += streamedText
            }
            progress.currentResponseText = ""

            // 无工具调用：若收尾前又有 steer 到达（Review P1-6），
            // 把它并入 input 再发一轮，而不是丢弃后返回。
            guard !calls.isEmpty else {
                if !pendingSteers.isEmpty {
                    progress.input.append(contentsOf: pendingSteers.map { .message($0) })
                    pendingSteers.removeAll()
                    continue
                }
                return progress.result(interrupted: false)
            }

            for call in calls {
                onEvent(.toolStarted(call))
                let output: String
                do {
                    output = try await executeTool(call)
                } catch let error as CodexTurnCancelled {
                    // 审批卡"取消"：中止整个 turn，不回填继续。
                    throw error
                } catch {
                    // 取消（含包装型）向上传播中止 turn；工具失败回填给模型继续。
                    if Self.isCancellation(error) {
                        throw error
                    }
                    output = "工具执行失败：\(error.localizedDescription)"
                }
                progress.toolCallCount += 1
                onEvent(.toolCompleted(call, output: output))
                progress.input.append(.functionCallOutput(CodexFunctionCallOutput(
                    id: "fco_\(UUID().uuidString)",
                    callID: call.callID,
                    output: [CodexInputContent(type: "input_text", text: output)]
                )))
            }
        }
    }

    // MARK: 上下文压缩

    /// 超阈值触发摘要压缩；失败/无缩减 → 降级保留原上下文（发 compactionFailed 审计事件）。
    private func maybeCompact(
        _ progress: TurnProgress,
        onEvent: @MainActor (CodexTurnEvent) -> Void
    ) async {
        guard let compactor, let summarize else { return }
        let estimated = compactor.estimateTokens(progress.input)
        guard compactor.shouldCompact(estimatedTokens: estimated) else { return }
        do {
            let summary = try await summarize(progress.input)
            let compacted = compactor.compact(input: progress.input, summary: summary)
            let after = compactor.estimateTokens(compacted)
            // 无缩减视为失败（对照 AgentCompaction.noCharacterReduction）→ 保留原上下文。
            guard after < estimated else {
                onEvent(.compactionFailed(reason: "压缩无缩减，保留原上下文"))
                return
            }
            progress.input = compacted
            onEvent(.compactionApplied(beforeTokens: estimated, afterTokens: after))
        } catch {
            // 失败降级：保留原上下文继续（对照 compact.rs PostTurn 失败静默语义）。
            onEvent(.compactionFailed(reason: error.localizedDescription))
        }
    }

    // MARK: 取消与超时分类

    /// 取消形态：CancellationError、URLError.cancelled、NSURLErrorCancelled（包装型）。
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError { return urlError.code == .cancelled }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// 超时形态：URLError.timedOut、NSURLErrorTimedOut。
    static func isTimeout(_ error: Error) -> Bool {
        if let urlError = error as? URLError { return urlError.code == .timedOut }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut
    }

    /// turn 进度（引用类型，供中断时构建部分结果）。
    private final class TurnProgress {
        var input: [CodexResponseInputItem]
        /// 已正常结束响应的可见文本（含工具调用前的 commentary）。
        var text = ""
        /// 当前响应已流出但尚未正常结束的文本（中断时并入 partial）。
        var currentResponseText = ""
        var toolCallCount = 0
        var totalUsage = CodexResponsesUsage()
        var sawUsage = false
        var responseIDs: [String] = []
        var requestCount = 0

        init(input: [CodexResponseInputItem]) {
            self.input = input
        }

        func result(interrupted: Bool) -> CodexTurnResult {
            CodexTurnResult(
                text: interrupted ? text + currentResponseText : text,
                toolCallCount: toolCallCount,
                usage: sawUsage ? totalUsage : nil,
                responseIDs: responseIDs,
                modelRequestCount: requestCount
            )
        }
    }
}
