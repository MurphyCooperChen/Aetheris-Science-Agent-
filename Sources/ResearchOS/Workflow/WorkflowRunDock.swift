import SwiftUI
import AppKit

struct WorkflowRunDock: View {
    let projection: WorkflowRunTimelineProjection?
    let summaries: [WorkflowRunSummary]
    let isReadOnly: Bool
    let canResume: Bool
    var showsCurrentResume: Bool = false
    var showsCurrentLogs: Bool = false
    var onSelectRun: (UUID) -> Void
    let onExitReplay: () -> Void
    let onResume: () -> Void
    let onRun: () -> Void
    let onFocusNode: (UUID) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(CodexTheme.border)
            if let projection {
                populated(projection)
            } else {
                emptyState
            }
        }
        .frame(height: projection == nil ? 42 : 104)
        .background(CodexTheme.inspector)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("画布运行记录")
    }

    private var emptyState: some View {
        HStack(spacing: 9) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.tertiary)
            Text("还没有运行记录")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.secondary)
            Text("运行后可在此回看状态、耗时、输出与日志。")
                .font(.system(size: 9))
                .foregroundStyle(CodexTheme.tertiary)
            Spacer()
            Button("运行一次试试", action: onRun)
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CodexTheme.accent)
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func populated(_ run: WorkflowRunTimelineProjection) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                Circle()
                    .fill(statusColor(run.status))
                    .frame(width: 7, height: 7)
                Text(isReadOnly ? "历史回放" : "Live 运行")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isReadOnly ? CodexTheme.orange : CodexTheme.secondary)
                Text(run.statusText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(statusColor(run.status))
                Text(run.durationText)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                Text(run.progressText)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                if let parent = run.parentRunID {
                    Text("续接 \(parent.uuidString.prefix(8))")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                Spacer()
                if showsCurrentResume {
                    Button("继续") { onResume() }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(CodexTheme.accent)
                        .disabled(!canResume)
                        .help(canResume ? "创建关联的新 run，复用校验通过的输出" : "没有可验证的检查点输出；请重新运行")
                }
                if showsCurrentLogs {
                    Button("查看日志") { onFocusNode(projection?.nodes.first?.nodeID ?? UUID()) }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.secondary)
                }
                if isReadOnly {
                    Text("只读 · 当前图未改变")
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.orange)
                    if canResume {
                        Button("继续此运行", action: onResume)
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(CodexTheme.accent)
                    }
                    Button("退出回放", action: onExitReplay)
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.secondary)
                }
                historyMenu
            }
            .frame(height: 22)

            HStack(spacing: 0) {
                ForEach(run.ticks) { tick in
                    let index = tick.id
                    HStack(spacing: 4) {
                        Circle().fill(CodexTheme.border).frame(width: 3, height: 3)
                        if let date = tick.date {
                            Text(date, style: .time)
                                .font(.system(size: 7.5, design: .monospaced))
                                .foregroundStyle(CodexTheme.tertiary)
                        } else if index == 0 {
                            Text("时间未知")
                                .font(.system(size: 7.5))
                                .foregroundStyle(CodexTheme.tertiary)
                        }
                    }
                    if index < run.ticks.count - 1 {
                        Rectangle().fill(CodexTheme.border).frame(height: 1)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 12)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(run.nodes) { node in
                        Button {
                            onFocusNode(node.nodeID)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Circle().fill(nodeStatusColor(node.status)).frame(width: 5, height: 5)
                                    Text(node.title).font(.system(size: 8.5, weight: .medium)).lineLimit(1)
                                    if node.cacheHit {
                                        Text("缓存").font(.system(size: 7)).foregroundStyle(CodexTheme.green)
                                    }
                                }
                                Text(node.logSummary ?? node.outputSummary ?? node.detail)
                                    .font(.system(size: 7.5))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .lineLimit(1)
                                if let duration = node.duration {
                                    Text(String(format: "%.1fs", duration))
                                        .font(.system(size: 7, design: .monospaced))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                            }
                            .frame(width: 142, alignment: .leading)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 5))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5).stroke(CodexTheme.border.opacity(0.65))
                            }
                        }
                        .buttonStyle(.plain)
                        .help(node.error ?? node.detail)
                    }
                }
            }
            .frame(height: 42)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var historyMenu: some View {
        Menu {
            if summaries.isEmpty {
                Text("当前图没有历史运行")
            }
            ForEach(summaries) { summary in
                Button {
                    onSelectRun(summary.id)
                } label: {
                    Text("\(summary.startedAt, style: .date) \(summary.startedAt, style: .time) · \(statusText(summary.status)) · \(summary.completedNodeCount)/\(summary.totalNodeCount)")
                }
            }
        } label: {
            Label("历史 run", systemImage: "clock.arrow.circlepath")
                .font(.system(size: 9))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("选择历史运行进行只读回放")
    }

    private func statusColor(_ status: WorkflowRunStatus) -> Color {
        switch status {
        case .succeeded: CodexTheme.green
        case .running, .queued: CodexTheme.blue
        case .failed: .red
        case .cancelled, .interrupted: CodexTheme.orange
        }
    }

    private func nodeStatusColor(_ status: WorkflowNodeStatus) -> Color {
        switch status {
        case .succeeded: CodexTheme.green
        case .running: CodexTheme.blue
        case .failed: .red
        case .skipped, .cancelled, .interrupted, .idle: CodexTheme.tertiary
        case .queued, .awaitingApproval, .awaitingCheckpoint: CodexTheme.orange
        }
    }

    private func statusText(_ status: WorkflowRunStatus) -> String {
        switch status {
        case .queued: "等待"
        case .running: "运行中"
        case .succeeded: "完成"
        case .failed: "失败"
        case .cancelled: "已停止"
        case .interrupted: "已中断"
        }
    }
}

struct WorkflowPreviewFile: Identifiable {
    let url: URL
    let root: URL
    var id: URL { url }
}

struct WorkflowRunFilePreviewSheet: View {
    let file: WorkflowPreviewFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.url.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                Button("完成") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
            }
            .padding(12)
            Divider()
            DocumentPreviewView(url: file.url, allowedRoot: file.root)
        }
        .frame(width: 900, height: 640)
        .background(CodexTheme.background)
    }
}
