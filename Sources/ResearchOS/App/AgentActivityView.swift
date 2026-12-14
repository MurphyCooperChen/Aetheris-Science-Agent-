import SwiftUI

/// Collapsible execution timeline embedded in an assistant message.
struct AgentTurnActivityView: View {
    let activity: AgentTurnActivity
    var compact = false
    var showsDetailsByDefault = false
    var expandToolDetails = false
    var onImportLiterature: (([LiteratureReference]) -> String)?

    @State private var showDetails = false
    @State private var showReasoning = false
    @State private var userToggledDetails = false

    init(
        activity: AgentTurnActivity,
        compact: Bool = false,
        showsDetailsByDefault: Bool = false,
        expandToolDetails: Bool = false,
        onImportLiterature: (([LiteratureReference]) -> String)? = nil
    ) {
        self.activity = activity
        self.compact = compact
        self.showsDetailsByDefault = showsDetailsByDefault
        self.expandToolDetails = expandToolDetails
        self.onImportLiterature = onImportLiterature
        _showDetails = State(initialValue: showsDetailsByDefault || expandToolDetails || activity.needsAttention)
    }

    private var toolCount: Int {
        activity.tools.count + activity.orphanTools.count
    }

    private var summary: String {
        if activity.needsAttention {
            if activity.tools.contains(where: { $0.status == .awaitingApproval }) {
                return "等待批准 · \(toolCount) 个工具动作"
            }
            return "\(activity.failureCount) 个动作未成功 · \(toolCount) 个工具动作"
        }
        if toolCount > 0 {
            return "已执行 \(toolCount) 个工具动作"
        }
        return "查看思考过程"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !activity.isEmpty {
                Button {
                    userToggledDetails = true
                    showDetails.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                            .font(.system(size: 7, weight: .semibold))
                            .frame(width: 9)
                        if activity.needsAttention {
                            Circle().fill(CodexTheme.orange).frame(width: 5, height: 5)
                        } else {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 9))
                                .foregroundStyle(CodexTheme.green)
                        }
                        Text(summary)
                            .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(activity.needsAttention ? CodexTheme.orange : CodexTheme.secondary)
                    .frame(minHeight: compact ? 23 : 27)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showDetails ? "收起执行过程" : "展开执行过程")
            }

            if showDetails {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(activity.reasoning) { item in
                        reasoningRow(item)
                    }
                    ForEach(activity.tools) { item in
                        AgentToolActivityRow(
                            item: item,
                            compact: compact,
                            expandedByDefault: expandToolDetails,
                            onImportLiterature: onImportLiterature
                        )
                    }
                    ForEach(activity.orphanTools) { item in
                        AgentToolActivityRow(
                            item: item,
                            compact: compact,
                            expandedByDefault: expandToolDetails,
                            onImportLiterature: onImportLiterature
                        )
                    }
                }
                .padding(.leading, compact ? 8 : 14)
                .overlay(alignment: .leading) {
                    Rectangle().fill(CodexTheme.border).frame(width: 1)
                }
            }
        }
        .onChange(of: activity.needsAttention) { _, needsAttention in
            if needsAttention && !userToggledDetails { showDetails = true }
        }
    }

    private func reasoningRow(_ item: AgentActivityItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.12)) { showReasoning.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 9))
                    Text(item.title)
                        .font(.system(size: 10, weight: .medium))
                    Text("提供商返回")
                        .font(.system(size: 8))
                        .foregroundStyle(CodexTheme.tertiary)
                    Spacer()
                    Image(systemName: showReasoning ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7))
                }
                .foregroundStyle(CodexTheme.secondary)
                .frame(minHeight: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showReasoning {
                Text(item.detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .textSelection(.enabled)
                    .lineLimit(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

private struct AgentToolActivityRow: View {
    let item: AgentActivityItem
    let compact: Bool
    var expandedByDefault = false
    var onImportLiterature: (([LiteratureReference]) -> String)?
    @State private var expanded: Bool
    @State private var importFeedback: String?

    init(
        item: AgentActivityItem,
        compact: Bool,
        expandedByDefault: Bool = false,
        onImportLiterature: (([LiteratureReference]) -> String)? = nil
    ) {
        self.item = item
        self.compact = compact
        self.expandedByDefault = expandedByDefault
        self.onImportLiterature = onImportLiterature
        _expanded = State(initialValue: expandedByDefault)
    }

    private var statusColor: Color {
        switch item.status {
        case .completed: CodexTheme.green
        case .failed: .red
        case .rejected: CodexTheme.tertiary
        case .awaitingApproval: CodexTheme.orange
        case .running: CodexTheme.blue
        case .none: CodexTheme.tertiary
        }
    }

    private var statusSymbol: String {
        switch item.status {
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .rejected: "xmark.circle"
        case .awaitingApproval: "hourglass.circle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .none: "circle.dotted"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: AgentActivityTitle.icon(item.toolName ?? ""))
                        .font(.system(size: 8.5))
                        .frame(width: 12)
                        .foregroundStyle(CodexTheme.secondary)
                    Image(systemName: statusSymbol)
                        .font(.system(size: 8))
                        .foregroundStyle(statusColor)
                    Text(item.title)
                        .font(.system(size: compact ? 9.5 : 10, weight: .medium))
                        .lineLimit(1)
                    if let statusTitle = item.statusTitle, item.status != .completed {
                        Text(statusTitle)
                            .font(.system(size: 8))
                            .foregroundStyle(statusColor)
                    }
                    if !item.detail.isEmpty {
                        Text(item.detail)
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(CodexTheme.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 6.5))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .foregroundStyle(CodexTheme.secondary)
                .padding(.horizontal, 7)
                .frame(minHeight: compact ? 25 : 29)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.title)，\(expanded ? "收起详情" : "展开详情")")
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            .accessibilityIdentifier("tool-\(item.callID ?? item.id)")

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let arguments = item.arguments, !arguments.isEmpty {
                        activityText(arguments, label: "参数")
                    }
                    if let result = item.result, !result.isEmpty {
                        activityText(result, label: "结果")
                    } else {
                        Text("暂无结果")
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    if let items = item.literatureItems, !items.isEmpty,
                       let onImportLiterature {
                        Button {
                            importFeedback = onImportLiterature(items)
                        } label: {
                            Label("入库到项目（\(items.count) 条）", systemImage: "square.and.arrow.down")
                                .font(.system(size: 9, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(CodexTheme.accent)
                    }
                    if let importFeedback {
                        Text(importFeedback)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.secondary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 8)
            }
        }
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border.opacity(0.7))
        }
    }

    private func activityText(_ text: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(CodexTheme.tertiary)
            Text(text)
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundStyle(CodexTheme.secondary)
                .textSelection(.enabled)
                .lineLimit(18)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AgentLiveActivityIndicator: View {
    let title: String
    var compact = false

    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.mini)
            Text(title)
                .font(.system(size: compact ? 9.5 : 10.5))
                .lineLimit(1)
        }
        .foregroundStyle(CodexTheme.tertiary)
        .padding(.leading, compact ? 4 : 36)
        .accessibilityLabel(title)
    }
}
