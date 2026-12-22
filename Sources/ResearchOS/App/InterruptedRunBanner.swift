import SwiftUI

struct InterruptedRunBanner: View {
    let run: AgentRunRecord
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.arrow.circlepath")
                .font(.system(size: 12))
                .foregroundStyle(CodexTheme.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("上次运行在退出时中断")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodexTheme.text)
                Text("已保留此前对话；可清理不完整回复后重新执行。已完成的写入可能重复。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("重新执行", action: onRetry)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("interrupted-run-retry")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(CodexTheme.tertiary)
            .help("关闭提示，运行记录仍保留")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CodexTheme.subtleFill)
        .overlay(alignment: .bottom) { Divider().overlay(CodexTheme.border) }
    }
}
