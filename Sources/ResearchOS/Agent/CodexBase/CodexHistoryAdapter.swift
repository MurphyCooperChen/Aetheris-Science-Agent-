import Foundation

/// 旧会话消息 → 新循环 Responses input items（FR-11 历史回放）。
/// 转换规则（对照 Responses 形态与 Codex 历史重建）：
/// - user → `message(role: user)`；
/// - assistant → 文本为 `message(role: assistant, output_text)`，其 toolCalls 依次为
///   `function_call`（callID = 旧 toolCall.id，供回填配对）；
/// - tool → 有配对 call 时为 `function_call_output`（callID 配对）；
///   无配对（旧数据缺 assistant toolCalls）降级为 user 文本，保留上下文不丢观察。
enum CodexHistoryAdapter {
    static func inputItems(for messages: [AgentMessage]) -> [CodexResponseInputItem] {
        let built = buildItems(for: messages)
        return normalizeMissingOutputs(built)
    }

    /// 对照 Codex `context_manager/normalize.rs`：为每个没有 output 的
    /// function_call 紧邻补 `aborted`，并移除孤儿 output。审批中/工具执行中/
    /// 进程退出留下的半轮历史不能原样发给 Responses（否则可能 400）。
    static func normalizeMissingOutputs(_ items: [CodexResponseInputItem]) -> [CodexResponseInputItem] {
        var outputCallIDs = Set<String>()
        for item in items {
            if case .functionCallOutput(let output) = item {
                outputCallIDs.insert(output.callID)
            }
        }
        var normalized: [CodexResponseInputItem] = []
        var callIDsSeen = Set<String>()
        var emittedOutputIDs = Set<String>()
        for item in items {
            switch item {
            case .functionCall(let call):
                normalized.append(item)
                callIDsSeen.insert(call.callID)
                if !outputCallIDs.contains(call.callID) {
                    normalized.append(abortedOutput(callID: call.callID))
                    emittedOutputIDs.insert(call.callID)
                }
            case .functionCallOutput(let output)
                where callIDsSeen.contains(output.callID) && !emittedOutputIDs.contains(output.callID):
                normalized.append(item)
                emittedOutputIDs.insert(output.callID)
            case .functionCallOutput:
                // 没有对应 call 的孤儿回填或重复 output：丢弃，避免上游拒绝。
                continue
            default:
                normalized.append(item)
            }
        }
        return normalized
    }

    private static func abortedOutput(callID: String) -> CodexResponseInputItem {
        .functionCallOutput(CodexFunctionCallOutput(
            id: "fco_aborted_" + callID,
            callID: callID,
            output: [CodexInputContent(type: "input_text", text: "aborted")]
        ))
    }

    private static func buildItems(for messages: [AgentMessage]) -> [CodexResponseInputItem] {
        var items: [CodexResponseInputItem] = []
        var pairedCallIDs = Set<String>()

        for message in messages {
            switch message.role {
            case .user:
                let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                items.append(.message(CodexInputMessage(
                    role: "user",
                    content: [CodexInputContent(type: "input_text", text: text)]
                )))

            case .assistant:
                let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    items.append(.message(CodexInputMessage(
                        role: "assistant",
                        content: [CodexInputContent(type: "output_text", text: text)]
                    )))
                }
                for call in message.toolCalls {
                    items.append(.functionCall(CodexFunctionCallInput(
                        id: call.id,
                        name: call.name,
                        arguments: call.argumentsJSON,
                        callID: call.id
                    )))
                    pairedCallIDs.insert(call.id)
                }

            case .system:
                let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { break }
                items.append(.message(CodexInputMessage(
                    role: "user",
                    content: [CodexInputContent(type: "input_text", text: "[历史系统提示] \(text)")]
                )))

            case .tool:
                guard let callID = message.toolCallID, !callID.isEmpty else { break }
                if pairedCallIDs.contains(callID) {
                    items.append(.functionCallOutput(CodexFunctionCallOutput(
                        id: "fco_" + callID,
                        callID: callID,
                        output: [CodexInputContent(type: "input_text", text: message.content)]
                    )))
                } else {
                    // 无配对 call：降级为 user 文本，避免孤立回填导致模型困惑。
                    let name = message.toolName ?? "工具"
                    items.append(.message(CodexInputMessage(
                        role: "user",
                        content: [CodexInputContent(
                            type: "input_text",
                            text: "[历史工具结果 \(name)] \(message.content)"
                        )]
                    )))
                }
            }
        }
        return items
    }
}
