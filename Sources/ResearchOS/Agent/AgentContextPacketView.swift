import SwiftUI

struct AgentContextPacketView: View {
    let packet: AgentContextPacket
    var isPreflight = false
    /// Optional because this view is also embedded outside a sheet.
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var expandedBlockIDs: Set<String> = []
    @State private var showSystemRules = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isPreflight ? "发送前上下文" : "本次实际上下文")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CodexTheme.text)
                    Text(isPreflight
                         ? "只包含显式选择与引用；工具尚未读取的资料不会显示为已读。"
                         : "包含实际发送的上下文块，以及运行中由工具读回的资料来源。")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(packet.blocks.count) 块 · ≈\(packet.estimatedTokens) tokens")
                    Text(packet.truncated || packet.blocks.contains(where: \.truncated) ? "存在截断" : "未截断")
                        .foregroundStyle(packet.truncated ? CodexTheme.orange : CodexTheme.secondary)
                }
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(CodexTheme.secondary)

                Button {
                    if let onClose { onClose() } else { dismiss() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(CodexTheme.secondary)
                .background(CodexTheme.faintFill, in: Circle())
                .overlay { Circle().stroke(CodexTheme.border) }
                .help("关闭")
                .accessibilityLabel("关闭上下文")
                .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(packet.blocks.filter { $0.kind != "system" || showSystemRules }) { block in
                        blockRow(block)
                    }
                    if !packet.blocks.contains(where: { $0.kind == "system" && showSystemRules }) {
                        Button("查看系统规则块") { showSystemRules = true }
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.accent)
                    }

                    if !packet.reads.isEmpty {
                        Text("工具实际读回 · \(packet.reads.count)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(CodexTheme.secondary)
                            .padding(.top, 5)
                        ForEach(packet.reads) { read in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(read.title, systemImage: "doc.text.magnifyingglass")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(CodexTheme.text)
                                if let source = read.source {
                                    Text(sourceLabel(source))
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(CodexTheme.secondary)
                                }
                                Text(read.detail)
                                    .font(.system(size: 9))
                                    .foregroundStyle(CodexTheme.secondary)
                                    .lineLimit(4)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6))
                        }
                    } else if !isPreflight {
                        Text("本次运行尚未记录论文、数据集或笔记读取。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.secondary)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 470, height: 540)
        .background(CodexTheme.background)
    }

    private func blockRow(_ block: AgentContextBlock) -> some View {
        let expanded = expandedBlockIDs.contains(block.id)
        return Button {
            if expanded { expandedBlockIDs.remove(block.id) } else { expandedBlockIDs.insert(block.id) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(block.title)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(CodexTheme.text)
                        .lineLimit(1)
                    Spacer()
                    Text(block.access.displayName)
                        .font(.system(size: 8.5))
                        .foregroundStyle(block.access == .read || block.access == .injected ? CodexTheme.green : CodexTheme.secondary)
                    Text("\(block.characterCount) 字")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                }
                if expanded {
                    Text(block.content)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if block.truncated {
                    Label("此块已截断，完整内容请查看原资源或节点产物", systemImage: "scissors")
                        .font(.system(size: 8.5))
                        .foregroundStyle(CodexTheme.orange)
                }
                if let source = block.source {
                    Text(sourceLabel(source))
                        .font(.system(size: 8.5))
                        .foregroundStyle(CodexTheme.secondary)
                }
            }
            .padding(9)
            .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sourceLabel(_ source: AgentContextSource) -> String {
        var parts: [String] = []
        if let paperID = source.paperID { parts.append("论文 \(paperID.uuidString.prefix(8))") }
        if let datasetID = source.datasetID { parts.append("数据集 \(datasetID.uuidString.prefix(8))") }
        if let nodeID = source.nodeID { parts.append("节点 \(nodeID.uuidString.prefix(8))") }
        if let portID = source.portID { parts.append("端口 \(portID)") }
        if let locator = source.locator { parts.append(locator) }
        return parts.isEmpty ? "项目资源" : parts.joined(separator: " · ")
    }
}
