import SwiftUI

struct InterruptSheet: View {
    let title: String
    let impact: InterruptImpact
    var onCancel: () -> Void
    var onStop: () -> Void
    var onResume: (() -> Void)?

    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(CodexTheme.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 16, weight: .semibold))
                    Text("停止不会删除已生成的报告、证据、原始数据或代码。")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.secondary)
                }
            }

            HStack(spacing: 18) {
                metric("\(impact.completedSteps)/\(impact.totalSteps)", "累计完成任务")
                metric("\(impact.retainedArtifacts.count)", "登记产物（含历史）")
                metric("\(impact.executedCommands.count)", "近期命令记录")
            }

            if !impact.runningSteps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("停止时仍在运行或等待")
                        .font(.system(size: 10, weight: .medium))
                    ForEach(impact.runningSteps.prefix(4), id: \.self) { step in
                        Text("• \(step)").font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("不可自动回滚的影响")
                    .font(.system(size: 10, weight: .medium))
                Text("已执行的命令、已写入的文件、已发送的外部查询和已产生的模型费用不能撤销；外部副作用需另行核对。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.secondary)
                Button(showDetails ? "收起文件与命令" : "查看将保留的文件与命令") {
                    showDetails.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 9))
                .foregroundStyle(CodexTheme.accent)
                if showDetails {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(impact.retainedArtifacts.prefix(30), id: \.self) { path in
                                Text(path).font(.system(size: 8.5, design: .monospaced))
                            }
                            ForEach(impact.executedCommands.prefix(20), id: \.self) { command in
                                Text(command).font(.system(size: 8.5, design: .monospaced))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 110)
                    .padding(8)
                    .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                }
            }

            if impact.canResume {
                Label(impact.resumeDetail ?? "停止后可从最近检查点继续；已成功且输入未变的步骤会复用。", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.secondary)
            } else if let detail = impact.resumeDetail {
                Text(detail).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
            }

            HStack {
                Spacer()
                Button("继续运行", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                if impact.canResume, let onResume {
                    Button("保留检查点并停止") {
                        onResume()
                    }
                }
                Button("保留内容并停止") { onStop() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("interrupt.confirmStop")
            }
        }
        .padding(22)
        .frame(width: 570)
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 15, weight: .semibold))
            Text(label).font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
