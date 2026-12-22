import Foundation

/// 宿主可通过抛出此错误表示用户或 Runtime 拒绝了工具调用。
enum AgentSubagentRunnerError: LocalizedError, Equatable {
    case denied(String)
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .denied(let message), .executionFailed(let message): message
        }
    }
}

@MainActor
final class AgentSubagentRunner {
    typealias ToolExecutor = @MainActor (ModelWireToolCall) async throws -> String
    typealias TimeoutScheduler = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Task<Void, Never>

    private let scheduleTimeout: TimeoutScheduler
    private let now: @MainActor () -> Date

    init(
        scheduleTimeout: TimeoutScheduler? = nil,
        now: (@MainActor () -> Date)? = nil
    ) {
        self.now = now ?? { Date() }
        self.scheduleTimeout = scheduleTimeout ?? { seconds, action in
            Task { @MainActor in
                let nanoseconds = UInt64(min(max(0, seconds), 600) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                action()
            }
        }
    }

    private enum Stop: Error {
        case budgetExceeded(String)
        case denied(String)
        case timedOut
    }

    private enum CancellationCause {
        case user
        case timeout
    }

    private final class TimeoutState: @unchecked Sendable {
        private let lock = NSLock()
        private var firstCause: CancellationCause?
        private var completed = false

        var didFire: Bool {
            lock.lock()
            defer { lock.unlock() }
            return firstCause == .timeout
        }

        var isUserCancellation: Bool {
            lock.lock()
            defer { lock.unlock() }
            return firstCause == .user
        }

        /// Returns true when timeout may cancel the operation. User cancellation
        /// always wins if it was recorded first, even if recovery passes deadline.
        func beginTimeout() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !completed, firstCause != .user else { return false }
            if firstCause == nil { firstCause = .timeout }
            return true
        }

        func markUserCancellation() {
            lock.lock()
            defer { lock.unlock() }
            if firstCause == nil { firstCause = .user }
        }

        func markCompleted() {
            lock.lock()
            defer { lock.unlock() }
            completed = true
        }
    }

    func run(
        request: AgentSubagentRequest,
        client: any AgentModelClient,
        tools: [ModelToolDefinition],
        executeTool: @escaping ToolExecutor
    ) async -> AgentSubagentResult {
        let startedAt = now()
        if let validationError = request.validationError() {
            return AgentSubagentResult(
                status: .failed,
                summaryMarkdown: "",
                findings: [],
                artifactPaths: [],
                toolCallCount: 0,
                duration: 0,
                errorMessage: validationError
            )
        }

        let allowedNames = request.role.allowedTools
        let visibleTools = tools.filter { allowedNames.contains($0.name) }
        let visibleNames = Set(visibleTools.map(\.name))
        let deadline = startedAt.addingTimeInterval(request.budget.timeoutSeconds)
        let timeoutState = TimeoutState()

        // 单独建立 operation，使整体 deadline 与父 Task 取消都能传递到模型和工具调用。
        let operation = Task { @MainActor in
            defer { timeoutState.markCompleted() }
            return await executeLoop(
                request: request,
                client: client,
                visibleTools: visibleTools,
                visibleNames: visibleNames,
                deadline: deadline,
                timeoutState: timeoutState,
                executeTool: executeTool
            )
        }

        let timeoutTask = scheduleTimeout(max(0, deadline.timeIntervalSinceNow)) {
            guard !Task.isCancelled, timeoutState.beginTimeout() else { return }
            operation.cancel()
        }

        var result = await withTaskCancellationHandler {
            if Task.isCancelled { timeoutState.markUserCancellation() }
            return await operation.value
        } onCancel: {
            timeoutState.markUserCancellation()
            operation.cancel()
        }
        timeoutState.markCompleted()
        timeoutTask.cancel()

        result.duration = max(0, now().timeIntervalSince(startedAt))
        result.summaryMarkdown = String(
            result.summaryMarkdown.prefix(max(0, request.budget.maxSummaryCharacters))
        )
        if let errorMessage = result.errorMessage {
            result.errorMessage = String(errorMessage.prefix(1_000))
        }
        if timeoutState.didFire {
            result.status = .partial
            result.stopReason = "timedOut"
            result.errorMessage = "子代理超过 \(Int(request.budget.timeoutSeconds)) 秒时限，已取消；以下是中断前已完成的有限观察，不是最终结论。"
            if result.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.summaryMarkdown = "未获得可用的最终模型摘要；任务在完成前超时。"
            }
        }
        return result
    }

    private func executeLoop(
        request: AgentSubagentRequest,
        client: any AgentModelClient,
        visibleTools: [ModelToolDefinition],
        visibleNames: Set<String>,
        deadline: Date,
        timeoutState: TimeoutState,
        executeTool: @escaping ToolExecutor
    ) async -> AgentSubagentResult {
        var messages = initialMessages(request)
        var toolCallCount = 0
        var completedTurns = 0
        var observations: [String] = []

        do {
            while completedTurns < request.budget.maxTurns {
                try checkActive(deadline: deadline)
                let turn = try await client.streamTurn(
                    systemPrompt: request.role.systemPrompt,
                    messages: messages,
                    tools: visibleTools,
                    onText: { _ in }
                )
                try checkActive(deadline: deadline)
                completedTurns += 1

                if turn.toolCalls.isEmpty {
                    guard !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return failure(
                            status: .failed,
                            message: "模型未返回最终文本。",
                            toolCallCount: toolCallCount
                        )
                    }
                    return AgentSubagentOutputParser.parse(
                        turn.text,
                        status: .ok,
                        toolCallCount: toolCallCount,
                        duration: 0
                    )
                }

                messages.append(ModelWireMessage(
                    role: "assistant",
                    content: turn.text.isEmpty ? nil : turn.text,
                    toolCalls: turn.toolCalls,
                    reasoningContent: turn.reasoning
                ))

                for call in turn.toolCalls {
                    try checkActive(deadline: deadline)
                    guard toolCallCount < request.budget.maxToolCalls else {
                        throw Stop.budgetExceeded("已达到最多 \(request.budget.maxToolCalls) 次工具调用。")
                    }
                    toolCallCount += 1

                    guard request.role.allowedTools.contains(call.name),
                          visibleNames.contains(call.name) else {
                        let message = "工具 \(call.name) 不在角色 \(request.role.rawValue) 的授权范围内，已拒绝执行。"
                        messages.append(toolMessage(call: call, content: message))
                        throw Stop.denied(message)
                    }

                    let output = try await executeTool(call)
                    observations.append(Self.partialObservation(tool: call.name, output: output))
                    try checkActive(deadline: deadline)
                    messages.append(toolMessage(call: call, content: output))
                }
            }
            throw Stop.budgetExceeded("已达到最多 \(request.budget.maxTurns) 轮模型调用。")
        } catch is CancellationError {
            return cancellationFailure(
                deadline: deadline,
                timeoutState: timeoutState,
                toolCallCount: toolCallCount,
                observations: observations
            )
        } catch let stop as Stop {
            switch stop {
            case .budgetExceeded(let message):
                return failure(status: .partial, message: message, toolCallCount: toolCallCount, observations: observations, stopReason: "budget_exceeded")
            case .denied(let message):
                return failure(status: .denied, message: message, toolCallCount: toolCallCount, observations: observations, partialOnInterruption: false)
            case .timedOut:
                return failure(status: .partial, message: "子代理已超过时限。", toolCallCount: toolCallCount, observations: observations, stopReason: "timedOut")
            }
        } catch let error as AgentSubagentRunnerError {
            if Self.isCancellation(error) {
                return cancellationFailure(
                    deadline: deadline,
                    timeoutState: timeoutState,
                    toolCallCount: toolCallCount,
                    observations: observations
                )
            }
            switch error {
            case .denied(let message):
                return failure(status: .denied, message: message, toolCallCount: toolCallCount, observations: observations, partialOnInterruption: false)
            case .executionFailed(let message):
                return failure(status: .failed, message: message, toolCallCount: toolCallCount, observations: observations, partialOnInterruption: false)
            }
        } catch {
            if Self.isCancellation(error) {
                return cancellationFailure(
                    deadline: deadline,
                    timeoutState: timeoutState,
                    toolCallCount: toolCallCount,
                    observations: observations
                )
            }
            let message = ModelErrorSanitizer.displayMessage(for: error)
            return failure(status: .failed, message: message, toolCallCount: toolCallCount, observations: observations, partialOnInterruption: false)
        }
    }

    private func initialMessages(_ request: AgentSubagentRequest) -> [ModelWireMessage] {
        let schema = """
        最终只输出一个 JSON 对象，不要使用 Markdown 代码围栏：
        {
          "summary_md": "不超过 \(request.budget.maxSummaryCharacters) 字符的结论摘要",
          "findings": [{"claim": "具体发现", "source": "可核验来源或 null"}],
          "artifacts": ["工作区相对产物路径"],
          "status": "ok | partial | failed",
          "error": "未完成原因或 null"
        }
        证据不足时必须在 summary_md 和 error 中说明，不得编造来源或产物。
        """
        let userContent = """
        <objective>
        \(request.objective)
        </objective>

        <context_digest>
        \(request.contextDigest.isEmpty ? "（无额外上下文）" : request.contextDigest)
        </context_digest>

        <deliverable_format>
        \(request.deliverableFormat)
        </deliverable_format>

        <output_schema>
        \(schema)
        </output_schema>
        """
        return [ModelWireMessage(role: "user", content: userContent)]
    }

    private func toolMessage(call: ModelWireToolCall, content: String) -> ModelWireMessage {
        ModelWireMessage(
            role: "tool",
            content: content,
            toolCallID: call.id,
            name: call.name
        )
    }

    private func checkActive(deadline: Date) throws {
        try Task.checkCancellation()
        if now() >= deadline { throw Stop.timedOut }
    }

    private func cancellationFailure(
        deadline: Date,
        timeoutState: TimeoutState,
        toolCallCount: Int,
        observations: [String]
    ) -> AgentSubagentResult {
        // URLSession 等底层客户端常把任务取消包装成 URLError.cancelled(-999)，
        // 而不是抛出 CancellationError。所有取消映射都必须在此区分 deadline 与
        // 用户主动取消，否则超时前已完成的工具观察会被丢弃。
        if timeoutState.didFire || (!timeoutState.isUserCancellation && !Task.isCancelled && now() >= deadline) {
            return failure(
                status: .partial,
                message: "子代理已超过时限。",
                toolCallCount: toolCallCount,
                observations: observations,
                stopReason: "timedOut"
            )
        }
        return failure(
            status: .cancelled,
            message: "子代理任务已取消。",
            toolCallCount: toolCallCount,
            observations: observations,
            partialOnInterruption: false
        )
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        if let modelError = error as? AgentModelError, case .cancelled = modelError {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private static func partialObservation(tool: String, output: String) -> String {
        let clipped = String(output.prefix(1_600))
        return "### \(tool)\n\(clipped)\n"
    }

    private func failure(
        status: AgentSubagentResult.Status,
        message: String,
        toolCallCount: Int,
        observations: [String] = [],
        partialOnInterruption: Bool = true,
        stopReason: String? = nil
    ) -> AgentSubagentResult {
        let isInterruption = partialOnInterruption && (
            status == .timedOut || status == .budgetExceeded
                || (status == .partial && stopReason != nil)
        )
        let includePartial = isInterruption
        let observationText = observations.isEmpty
            ? "（中断前没有已完成的工具观察。）"
            : observations.suffix(4).joined(separator: "\n\n")
        let summary = includePartial ? """
        【部分结果，不是最终结论；需主代理重新核验】任务未完整结束（\(message)）。以下为中断前已完成工具观察的有限摘录：

        \(observationText)
        """ : ""
        return AgentSubagentResult(
            status: includePartial ? .partial : status,
            summaryMarkdown: summary,
            findings: [],
            artifactPaths: [],
            toolCallCount: toolCallCount,
            duration: 0,
            errorMessage: message,
            stopReason: stopReason
        )
    }
}
