import SwiftUI

extension Notification.Name {
    static let researchOSShowRoadmap = Notification.Name("ResearchOSShowRoadmap")
}

/// Single user-facing place for capabilities that are intentionally not part of
/// the current local workflow. Settings rows describe the current state; this
/// page is the only forward-looking roadmap.
struct CapabilityRoadmapView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("能力路线图")
                        .font(.system(size: 16, weight: .semibold))
                    Text("只列出尚未提供的能力；当前版本可用的研究、论文、画布与文件功能不受影响。")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(18)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    roadmapGroup(
                        "研究自动化与扩展",
                        rows: [
                            ("插件与 MCP", "当前不能安装第三方插件或连接 MCP 服务；不会显示虚假的连接状态。"),
                            ("定时与自动规划", "当前任务由你手动发起；没有后台定时执行或无人值守规划。"),
                            ("远程与并行设备", "当前只使用本机工作区，不提供 SSH、移动端或远程设备执行。")
                        ]
                    )
                    roadmapGroup(
                        "账户与协作",
                        rows: [
                            ("云端资料与公开主页", "当前没有云端资料编辑、公开分享或成就系统。"),
                            ("团队协作", "当前没有多人团队、云端部署、成员通知或共享任务。"),
                            ("购买与充值", "当前不提供支付、充值、套餐升级或邀请奖励；账户页只显示真实登录与积分状态。")
                        ]
                    )
                    Text("排期以正式发布说明为准。未列出的设置项仅表示当前不支持，不代表已经规划或即将上线。")
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.tertiary)
                        .padding(.top, 2)
                }
                .padding(18)
            }
        }
        .frame(width: 620, height: 520)
        .background(CodexTheme.background)
    }

    private func roadmapGroup(_ title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(CodexTheme.secondary)
            ForEach(rows, id: \.0) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.0)
                        .font(.system(size: 11, weight: .medium))
                    Text(row.1)
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
            }
        }
    }
}
