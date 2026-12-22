import Foundation

/// 新循环一轮的历史记录盒（Review P1-4）：
/// toolStarted 时追加 assistant(function_call)，toolCompleted 时紧随其后
/// 追加 tool(output)，保持 Responses input 的 call→output 相邻顺序；
/// 下一轮 `CodexHistoryAdapter` 可完整配对重建，不再把工具结果降级为孤儿文本。
@MainActor
final class CodexTurnJournal {
    var conversation: AgentConversation
    private(set) var recordedCallIDs = Set<String>()

    func markRecorded(_ callID: String) {
        recordedCallIDs.insert(callID)
    }

    init(conversation: AgentConversation) {
        self.conversation = conversation
    }

    func recordOutput(
        callID: String,
        name: String,
        output: String,
        artifactPaths: [String]? = nil,
        literatureItems: [LiteratureReference]? = nil
    ) {
        if let index = conversation.messages.lastIndex(where: { message in
            message.role == .assistant && message.toolCalls.contains { $0.id == callID }
        }), let callIndex = conversation.messages[index].toolCalls.firstIndex(where: { $0.id == callID }) {
            conversation.messages[index].toolCalls[callIndex].status = .completed
            conversation.messages[index].toolCalls[callIndex].result = output
            if let artifactPaths {
                conversation.messages[index].toolCalls[callIndex].artifactPaths = artifactPaths
            }
        }
        // 固定研究执行（executeResearchOperation）可能已自行追加 tool 消息；
        // 同一 callID 只保留一条观察，避免下一轮历史重复。
        if let index = conversation.messages.firstIndex(where: {
            $0.role == .tool && $0.toolCallID == callID
        }) {
            if let literatureItems {
                conversation.messages[index].literatureItems = literatureItems
            }
            return
        }
        conversation.messages.append(AgentMessage(
            role: .tool,
            content: output,
            toolCallID: callID,
            toolName: name,
            literatureItems: literatureItems
        ))
    }

    /// 任何退出路径（模型错误/取消/审批中止）都把 journal 的最新消息交回，
    /// 避免 AgentRuntime 用 turn 开始时的旧 conversation 覆盖已落盘工具记录。
    func sync(to target: inout AgentConversation) {
        target = conversation
    }

    /// 合并科研桥的计划/引用（此前只在成功路径执行，失败/中断会丢）。
    func mergeResearchState(_ state: CodexResearchBridge.SessionState) {
        if let plan = state.plan {
            conversation.plan = AgentPlanEngine.mergeModelUpdate(plan, previous: conversation.plan)
        }
        for citation in state.citations where !conversation.citations.contains(where: {
            $0.paperID == citation.paperID && $0.locator == citation.locator && $0.excerpt == citation.excerpt
        }) {
            conversation.citations.append(citation)
        }
    }
}
