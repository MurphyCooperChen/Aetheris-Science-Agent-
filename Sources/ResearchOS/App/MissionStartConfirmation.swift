import Foundation
import SwiftUI

struct MissionStartRequest: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var profileID: UUID?
    var conversationID: UUID?
    var paperNodeID: String?
    var authorization: MissionAuthorization
    var budget: MissionBudget
    var template: MissionTemplate?
    var deliverables: MissionDeliverableSelection

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

enum MissionStartConfirmation {
    static func make(
        question: String,
        profileID: UUID?,
        conversationID: UUID?,
        paperNodeID: String? = nil,
        approvalMode: String,
        deliverables: MissionDeliverableSelection
    ) -> MissionStartRequest {
        var authorization = MissionAuthorization()
        authorization.literatureSearch = true
        authorization.writeNotes = approvalMode != "manual"
        authorization.existingDataAnalysis = approvalMode != "manual"
        // Code execution is opt-in for every new autonomous research run.
        authorization.executeCode = false
        authorization.networkForCode = false
        var budget = MissionBudget()
        budget.maxModelCalls = 1_000
        return MissionStartRequest(
            question: question,
            profileID: profileID,
            conversationID: conversationID,
            paperNodeID: paperNodeID,
            authorization: authorization,
            budget: budget,
            template: nil,
            deliverables: deliverables
        )
    }
}

struct MissionStartConfirmationSheet: View {
    let request: MissionStartRequest
    let projectName: String
    let paperTitle: String?
    let onConfirm: (Bool) -> Void
    let onCancel: () -> Void

    @State private var executeCode = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 20))
                    .foregroundStyle(CodexTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("确认启动研究任务")
                        .font(.system(size: 16, weight: .semibold))
                    Text("启动后先规划任务图，再按节点生成候选产物；科学结论与质量门仍由你确认。")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                detailRow("项目", projectName)
                if let paperTitle { detailRow("论文", paperTitle) }
                // 产物完全由用户提示词决定，这里不再展示或要求勾选交付格式。
                detailRow("研究问题", request.question)
            }
            .padding(12)
            .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(CodexTheme.border) }

            VStack(alignment: .leading, spacing: 9) {
                permissionRow("文献检索", "允许向已配置的研究服务发送公开查询；不会自动下载 PDF。", enabled: true)
                permissionRow("笔记与已有数据分析", request.authorization.writeNotes ? "按当前审批模式执行，写入和排除仍需确认。" : "启动后逐次请求批准。", enabled: request.authorization.writeNotes)
                Toggle(isOn: $executeCode) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("允许执行代码与受限命令")
                            .font(.system(size: 11, weight: .medium))
                        Text("默认关闭。开启后仍使用白名单、工作区目录和既有审批；代码网络访问始终关闭。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("mission.start.executeCode")
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("确认并启动") { onConfirm(executeCode) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("mission.start.confirm")
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { executeCode = request.authorization.executeCode }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CodexTheme.tertiary)
                .frame(width: 56, alignment: .leading)
            Text(value.isEmpty ? "未指定" : value)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
                .lineLimit(5)
                .textSelection(.enabled)
        }
    }

    private func permissionRow(_ title: String, _ detail: String, enabled: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(enabled ? CodexTheme.green : CodexTheme.tertiary)
                .font(.system(size: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 11, weight: .medium))
                Text(detail).font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
            }
        }
    }
}
