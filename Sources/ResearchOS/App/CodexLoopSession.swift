import Foundation
import SwiftUI

// MARK: - 活动项

/// 工具活动项（场景2：工具 started/completed 渲染行）。
struct CodexLoopActivityItem: Identifiable, Equatable {
    enum Status: Equatable {
        case running
        case completed
    }

    var id: String { callID }
    var callID: String
    var name: String
    var status: Status
    var output: String?
}

// MARK: - 会话模型

/// 新循环（CodexTurnRunner/CodexToolHost）的会话视图模型（FR-10）：
/// 把 CodexTurnEvent 与三态审批桥接为 UI 可消费状态，覆盖五场景——
/// 流式文本、活动项、审批卡、打断/恢复（保留已完成观察）、usage/错误。
/// 另将关键事件落 rollout（CodexThreadStore，FR-1）。
@MainActor
final class CodexLoopSession: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        /// 打断：保留已完成观察（partial）。
        case interrupted(partial: CodexTurnResult)
        case completed(result: CodexTurnResult)
        case failed(message: String)
    }

    /// 五场景显示状态（渲染分支优先级：审批 > 流式 > 打断 > 活动/完成/错误）。
    enum Display: Equatable {
        case approval(CodexToolApprovalRequest)
        case streaming(String)
        case interrupted(CodexTurnResult)
        case activity(items: [CodexLoopActivityItem], running: Bool)
        case completed(CodexTurnResult)
        case failed(String)
        case idle
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var streamingText = ""
    @Published private(set) var activity: [CodexLoopActivityItem] = []
    @Published private(set) var lastRequestUsage: CodexResponsesUsage?
    @Published private(set) var compactionNote: String?
    @Published var pendingApproval: CodexToolApprovalRequest?

    private var runner: CodexTurnRunner?
    private var runTask: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<CodexApprovalDecision, Never>?
    private let threadStore: CodexThreadStore?
    private let threadID: String

    init(threadID: String = UUID().uuidString, threadStore: CodexThreadStore? = nil) {
        self.threadID = threadID
        self.threadStore = threadStore
    }

    deinit {
        runTask?.cancel()
    }

    // MARK: 显示状态（五场景渲染分支）

    func displayState() -> Display {
        if let pendingApproval { return .approval(pendingApproval) }
        switch phase {
        case .idle:
            return .idle
        case .running where !streamingText.isEmpty:
            return .streaming(streamingText)
        case .running:
            return .activity(items: activity, running: true)
        case .interrupted(let partial):
            return .interrupted(partial)
        case .completed(let result):
            // 活动项历史由容器独立渲染，完成态直接显示 completed（含 usage）。
            return .completed(result)
        case .failed(let message):
            return .failed(message)
        }
    }

    // MARK: 启动一轮

    /// 启动一轮 turn。`initialInput` 由调用方用 CodexPromptAssembler 组装。
    func start(
        initialInput: [CodexResponseInputItem],
        using makeRunner: @MainActor () -> CodexTurnRunner
    ) {
        guard phase == .idle || isTerminal else { return }
        resetTurnState()
        let runner = makeRunner()
        self.runner = runner
        phase = .running
        record(prompt: initialInput)

        runTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await runner.run(initialInput: initialInput) { [weak self] event in
                    self?.apply(event)
                }
                self.finish(result)
            } catch let error as CodexTurnInterrupted {
                self.phase = .interrupted(partial: error.partial)
                self.streamingText = ""
                self.record(event: .turnFailed(message: "interrupted"))
            } catch let error as CodexTurnCancelled {
                self.phase = .failed(message: error.localizedDescription)
                self.record(event: .turnFailed(message: "cancelled"))
            } catch let error as CodexTurnError {
                self.phase = .failed(message: error.localizedDescription)
                self.record(event: .turnFailed(message: error.localizedDescription))
            } catch {
                self.phase = .failed(message: error.localizedDescription)
                self.record(event: .turnFailed(message: error.localizedDescription))
            }
        }
    }

    private var isTerminal: Bool {
        switch phase {
        case .completed, .failed, .interrupted: true
        case .idle, .running: false
        }
    }

    private func resetTurnState() {
        streamingText = ""
        activity = []
        lastRequestUsage = nil
        compactionNote = nil
        pendingApproval = nil
        approvalContinuation?.resume(returning: .cancelled)
        approvalContinuation = nil
    }

    // MARK: 控制（interrupt / steer / 恢复）

    /// 打断进行中轮次：runner 取消 → `CodexTurnInterrupted` 保留已完成观察。
    func interrupt() {
        guard phase == .running else { return }
        runTask?.cancel()
    }

    /// turn 进行中追加输入（不重启轮）。
    func steer(_ text: String) {
        guard phase == .running else { return }
        runner?.steer(text)
    }

    /// 中断后恢复：清理尾部、以 partial 为起点重新发起（调用方补 initialInput）。
    func acknowledgeInterrupt() {
        guard case .interrupted = phase else { return }
        phase = .idle
        activity = []
        streamingText = ""
    }

    // MARK: 审批桥（场景3）

    /// host/bridge 的审批回调：挂起 UI等待用户三态响应。
    func requestApproval(_ request: CodexToolApprovalRequest) async -> CodexApprovalDecision {
        pendingApproval = request
        return await withCheckedContinuation { continuation in
            approvalContinuation = continuation
        }
    }

    /// 用户点击 批准 / 拒绝 / 取消。
    func resolveApproval(_ decision: CodexApprovalDecision) {
        guard pendingApproval != nil else { return }
        pendingApproval = nil
        approvalContinuation?.resume(returning: decision)
        approvalContinuation = nil
    }

    /// 注入 CodexToolHost 的审批回调。
    var approvalHandler: CodexToolApprovalHandler {
        { [weak self] request in
            await self?.requestApproval(request) ?? .cancelled
        }
    }

    // MARK: 事件应用

    private func apply(_ event: CodexTurnEvent) {
        switch event {
        case .model(.outputTextDelta(let delta)):
            streamingText += delta
        case .model(.completed(_, let usage)):
            if let usage { lastRequestUsage = usage }
        case .model:
            break
        case .toolStarted(let call):
            activity.removeAll { $0.callID == call.callID }
            activity.append(CodexLoopActivityItem(
                callID: call.callID, name: call.name, status: .running
            ))
        case .toolCompleted(let call, let output):
            if let index = activity.firstIndex(where: { $0.callID == call.callID }) {
                activity[index].status = .completed
                activity[index].output = output
            }
        case .compactionApplied(let before, let after):
            compactionNote = "上下文已压缩（约 \(before) → \(after) tokens）"
        case .compactionFailed(let reason):
            compactionNote = "上下文压缩未生效：\(reason)"
        }
    }

    private func finish(_ result: CodexTurnResult) {
        streamingText = ""
        phase = .completed(result: result)
        record(event: .turnCompleted(usage: CodexUsage(
            inputTokens: result.usage?.inputTokens ?? 0,
            outputTokens: result.usage?.outputTokens ?? 0
        )))
    }

    // MARK: rollout 落盘（FR-1）

    private func record(prompt input: [CodexResponseInputItem]) {
        guard let threadStore else { return }
        for item in input {
            if case .message(let message) = item,
               message.role == "user",
               let text = message.content.first?.text {
                try? threadStore.recordUserPrompt(threadID: threadID, text: text)
            }
        }
        try? threadStore.append(threadID: threadID, record: .init(payload: .event(.threadStarted(threadID: threadID))))
        try? threadStore.append(threadID: threadID, record: .init(payload: .event(.turnStarted)))
    }

    private func record(event: CodexEvent) {
        guard let threadStore else { return }
        try? threadStore.append(threadID: threadID, record: .init(payload: .event(event)))
    }

    /// 释放运行任务（视图销毁时调用）。
    func shutdown() {
        approvalContinuation?.resume(returning: .cancelled)
        approvalContinuation = nil
        runTask?.cancel()
        runTask = nil
    }
}
