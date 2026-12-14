import Foundation

/// 把异常退出留下的不完整回合裁剪回最后一条 user 消息，
/// 避免孤立的 tool 消息或带未配对 toolCalls 的 assistant 被重新发送给模型。
enum InterruptedTurnCleaner {
    /// 返回被移除的消息数。若最后一条 user 之后没有内容则不改动；
    /// 若完全没有 user 消息，为保护历史不做任何改动。
    @discardableResult
    static func trimIncompleteTail(_ conversation: inout AgentConversation) -> Int {
        guard let lastUser = conversation.messages.lastIndex(where: { $0.role == .user }) else { return 0 }
        let removeCount = conversation.messages.count - (lastUser + 1)
        guard removeCount > 0 else { return 0 }
        conversation.messages.removeSubrange((lastUser + 1)...)
        conversation.updatedAt = Date()
        return removeCount
    }

    /// 校验 wire 历史是否满足最基本的工具配对：
    /// 每个 tool 消息必须能在此前的 assistant.toolCalls 中找到同 ID；
    /// 每个带 toolCalls 的 assistant 后面都应有对应数量的 tool 结果。
    static func hasValidToolSequence(_ messages: [AgentMessage]) -> Bool {
        var pendingToolIDs = Set<String>()
        for message in messages {
            switch message.role {
            case .assistant:
                if !pendingToolIDs.isEmpty { return false }
                pendingToolIDs = Set(message.toolCalls.map(\.id))
            case .tool:
                guard let callID = message.toolCallID, pendingToolIDs.contains(callID) else { return false }
                pendingToolIDs.remove(callID)
            default:
                break
            }
        }
        return pendingToolIDs.isEmpty
    }
}
