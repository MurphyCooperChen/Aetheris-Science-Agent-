import SwiftUI

struct MissionFeedbackCard: View {
    let runID: UUID?
    let existing: MissionFeedback?
    var onSubmit: ((String, String) -> Void)?
    var onFollowUp: ((String) -> Void)?

    @State private var reason = ""
    @State private var showReason = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("这次交付对你有帮助吗？")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(CodexTheme.secondary)
                feedbackButton("hand.thumbsup", label: "满意", rating: "up")
                feedbackButton("hand.thumbsdown", label: "不满意", rating: "down")
                Spacer()
                Button("继续追问") {
                    onFollowUp?("请基于本轮产物和证据继续回答：")
                }
                Button("换一版") {
                    onFollowUp?("请保留已核实的证据与引用，重新组织一版交付，并说明与上一版的主要差异：")
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 9))
            .foregroundStyle(CodexTheme.secondary)

            if showReason || existing?.rating == "down" {
                HStack(spacing: 7) {
                    TextField("可选：说明缺失、错误或需要改进的地方", text: $reason)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit { submit("down") }
                    Button("提交反馈") { submit(existing?.rating ?? "down") }
                        .controlSize(.small)
                        .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let existing, !existing.reason.isEmpty {
                Text("已记录：\(existing.reason)")
                    .font(.system(size: 8.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(CodexTheme.border) }
        .onAppear { reason = existing?.reason ?? "" }
    }

    private func feedbackButton(_ systemImage: String, label: String, rating: String) -> some View {
        Button {
            if rating == "down" {
                showReason = true
            } else {
                onSubmit?(rating, "")
            }
        } label: {
            Label(label, systemImage: systemImage)
                .foregroundStyle(existing?.rating == rating ? CodexTheme.accent : CodexTheme.secondary)
        }
        .accessibilityIdentifier("mission.feedback.\(rating)")
    }

    private func submit(_ rating: String) {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSubmit?(rating, trimmed)
        showReason = false
    }
}
