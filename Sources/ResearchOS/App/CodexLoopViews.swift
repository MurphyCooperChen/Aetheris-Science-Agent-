import SwiftUI

// MARK: - 场景3：审批卡（三态：批准 / 拒绝 / 取消）

/// 新循环审批卡：渲染 `CodexToolApprovalRequest`（reviewText 含 diff/命令+沙箱档位）。
struct CodexLoopApprovalCard: View {
    let request: CodexToolApprovalRequest
    let isResolving: Bool
    let onDecide: (CodexApprovalDecision) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.orange)
                Text(request.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(CodexTheme.orange)
                Spacer()
                Text(request.toolName)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            Text(request.summary)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
                .lineLimit(expanded ? nil : 3)
            if request.dangerous {
                Label("危险操作：请核对完整内容后再批准。", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.orange)
            }
            if expanded {
                ScrollView {
                    Text(request.reviewText)
                        .font(.system(size: 9.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(8)
                .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Button(expanded ? "收起内容" : "审阅完整内容") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexTheme.accent)
                    .disabled(isResolving)
                Spacer()
                CodexButton(title: "取消本轮", compact: true) { onDecide(.cancelled) }
                    .disabled(isResolving)
                CodexButton(title: "拒绝", compact: true) { onDecide(.denied) }
                    .disabled(isResolving)
                CodexButton(title: "批准", style: .primary, compact: true) { onDecide(.approved) }
                    .disabled(isResolving)
            }
        }
        .padding(12)
        .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(CodexTheme.orange.opacity(0.28)) }
        .accessibilityIdentifier("loop-approval-\(request.callID)")
    }
}

// MARK: - 场景2：活动项行

struct CodexLoopActivityRow: View {
    let item: CodexLoopActivityItem
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if item.status == .running {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.green)
                }
                Text(item.name)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.secondary)
                Spacer()
                if let output = item.output, output.count > 120 {
                    Button(expanded ? "收起" : "展开结果") { expanded.toggle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.tertiary)
                }
            }
            if expanded, let output = item.output {
                Text(output)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                    .lineLimit(24)
                    .textSelection(.enabled)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
    }
}

// MARK: - 场景4：打断 / 恢复条

struct CodexLoopInterruptedBar: View {
    let partial: CodexTurnResult
    let onResume: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.orange)
                Text("本轮已打断；已完成的观察已保留")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodexTheme.orange)
                Spacer()
            }
            Text(partialSummary)
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                CodexButton(title: "继续对话", style: .primary, compact: true, action: onResume)
                CodexButton(title: "放弃这轮", compact: true, action: onDiscard)
            }
        }
        .padding(11)
        .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(CodexTheme.orange.opacity(0.3)) }
        .accessibilityIdentifier("loop-interrupted")
    }

    private var partialSummary: String {
        var parts: [String] = []
        if !partial.text.isEmpty { parts.append(partial.text) }
        parts.append("\(partial.modelRequestCount) 次模型请求 · \(partial.toolCallCount) 次工具调用")
        if let usage = partial.usage {
            parts.append("tokens ↑\(usage.inputTokens) ↓\(usage.outputTokens)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 场景5：usage / 错误条

struct CodexLoopUsageBar: View {
    let usage: CodexResponsesUsage?
    let compactionNote: String?
    let errorMessage: String?
    var usageVisible: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let errorMessage {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(errorMessage).lineLimit(3)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.orange)
            }
            if let usage {
                HStack(spacing: 10) {
                    Label("↑\(usage.inputTokens)", systemImage: "arrow.up")
                    Label("↓\(usage.outputTokens)", systemImage: "arrow.down")
                    if usage.totalTokens > 0 {
                        Text("共 \(usage.totalTokens) tokens")
                    }
                    Spacer()
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(CodexTheme.tertiary)
                .opacity(usageVisible ? 1 : 0)
                .accessibilityHidden(!usageVisible)
                .animation(.easeOut(duration: 0.12), value: usageVisible)
            }
            if let compactionNote {
                Label(compactionNote, systemImage: "arrow.down.right.circle")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 34)
        .padding(.bottom, 7)
    }
}

// MARK: - 容器：五场景组合

/// 新循环对话列：流式文本 + 活动项 + 审批卡（置底）+ 打断恢复 + usage/错误。
struct CodexLoopConversationView: View {
    @ObservedObject var session: CodexLoopSession
    var title: String = "新循环会话"
    var onResumeInterrupted: (() -> Void)?
    var onSend: ((String) -> Void)?
    @State private var draft = ""
    @State private var isConversationHovered = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text(title)
                            .font(.system(size: 11))
                            .foregroundStyle(CodexTheme.tertiary)

                        if !completedText.isEmpty {
                            assistantBlock(completedText)
                        }
                        ForEach(session.activity) { item in
                            CodexLoopActivityRow(item: item)
                        }
                        if case .streaming(let text) = session.displayState() {
                            assistantBlock(text)
                                .id("loop-streaming")
                        }
                        if case .interrupted(let partial) = session.displayState() {
                            CodexLoopInterruptedBar(
                                partial: partial,
                                onResume: { onResumeInterrupted?() ?? session.acknowledgeInterrupt() },
                                onDiscard: { session.acknowledgeInterrupt() }
                            )
                            .id("loop-interrupted")
                        }
                        Color.clear.frame(height: 1)
                    }
                    .padding(.horizontal, 38)
                    .padding(.vertical, 25)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: session.streamingText) { _, _ in
                    proxy.scrollTo("loop-streaming", anchor: .bottom)
                }
            }

            CodexLoopUsageBar(
                usage: session.lastRequestUsage ?? completedUsage,
                compactionNote: session.compactionNote,
                errorMessage: errorMessage,
                usageVisible: isConversationHovered
            )

            if let request = session.pendingApproval {
                CodexLoopApprovalCard(
                    request: request,
                    isResolving: false,
                    onDecide: { session.resolveApproval($0) }
                )
                .frame(maxWidth: 760)
                .padding(.horizontal, 30)
                .padding(.bottom, 9)
            }

            composer
        }
        .background(CodexTheme.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hovering in
            isConversationHovered = hovering
        }
    }

    private var completedText: String {
        if case .completed(let result) = session.phase { return result.text }
        return ""
    }

    private var completedUsage: CodexResponsesUsage? {
        if case .completed(let result) = session.phase { return result.usage }
        return nil
    }

    private var errorMessage: String? {
        if case .failed(let message) = session.phase { return message }
        return nil
    }

    private func assistantBlock(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "sparkles")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CodexTheme.text)
                .frame(width: 25, height: 25)
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.strongBorder) }
            VStack(alignment: .leading, spacing: 7) {
                Text("Aetheris")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodexTheme.secondary)
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(CodexTheme.text)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(CodexTheme.text)
                .lineLimit(1...6)
                .onSubmit(send)

            if session.phase == .running {
                Button { session.interrupt() } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.text)
                        .frame(width: 29, height: 29)
                        .background(CodexTheme.selected, in: Circle())
                }
                .buttonStyle(.plain)
                .help("打断本轮（保留已完成观察）")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(canSend ? CodexTheme.background : CodexTheme.tertiary)
                        .frame(width: 29, height: 29)
                        .background(canSend ? CodexTheme.text : CodexTheme.strongBorder, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).stroke(CodexTheme.border, lineWidth: 0.5)
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 10)
    }

    private var placeholder: String {
        session.phase == .running ? "追加指令（steer，不重启本轮）…" : "向科研 Agent 提问…"
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        if session.phase == .running {
            session.steer(text)
        } else {
            onSend?(text)
        }
    }
}
