import SwiftUI

/// 输入框内的模型选择与思考强度。模型配置由 AgentStore 持久化，
/// 普通对话、任务侧边对话和后续 Mission 调用共享同一选择。
struct ModelPickerControl: View {
    @Environment(AgentStore.self) private var agentStore
    @Binding var showingModelSettings: Bool

    @State private var showingPopover = false
    @State private var showingReasoningPopover = false
    @State private var hoveringReasoning = false

    private var selected: ModelProfile? { agentStore.selectedProfile }

    var body: some View {
        HStack(spacing: 7) {
            Button {
                showingPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Text(selected?.displayName ?? selected?.name ?? "配置模型")
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                }
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
                modelList
            }
            .help("选择云端或本地模型")
            .accessibilityLabel("选择模型")

            if let selected, selected.supportsReasoning {
                reasoningControl(selected)
            }
        }
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("模型")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CodexTheme.text)
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 7)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(agentStore.snapshot.profiles.filter(\.isEnabled)) { profile in
                        Button {
                            agentStore.selectProfile(profile.id)
                            showingPopover = false
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: profile.provider == .aetherisCloud ? "cloud.fill" : "cpu")
                                    .font(.system(size: 10))
                                    .frame(width: 16)
                                    .foregroundStyle(CodexTheme.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.displayName ?? profile.name)
                                        .font(.system(size: 11.5, weight: selected?.id == profile.id ? .medium : .regular))
                                        .foregroundStyle(CodexTheme.text)
                                        .lineLimit(1)
                                    Text(profile.provider == .aetherisCloud ? "Aetheris 云端中继" : profile.modelID)
                                        .font(.system(size: 9))
                                        .foregroundStyle(CodexTheme.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if selected?.id == profile.id {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(CodexTheme.accent)
                                }
                            }
                            .padding(.horizontal, 11)
                            .frame(minHeight: 42)
                            .background(selected?.id == profile.id ? CodexTheme.selectedWeak : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
            }
            .frame(maxHeight: 330)

            Divider().overlay(CodexTheme.border)
            Button {
                showingPopover = false
                showingModelSettings = true
            } label: {
                Label("管理模型与 API Key", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.secondary)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 286)
        .background(CodexTheme.background)
    }

    private func reasoningControl(_ profile: ModelProfile) -> some View {
        let effort = profile.reasoningEffort ?? .high
        return Button {
            showingReasoningPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "brain")
                    .font(.system(size: 10))
                Text(effort.title)
                    .font(.system(size: 9.5))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 6.5, weight: .semibold))
            }
            .foregroundStyle(effort == .off ? CodexTheme.tertiary : CodexTheme.secondary)
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(CodexTheme.subtleFill.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border.opacity(0.65))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringReasoning = $0 }
        .help("调整思考程度")
        .accessibilityLabel("思考程度：\(effort.title)")
        .popover(isPresented: $showingReasoningPopover, arrowEdge: .bottom) {
            reasoningPopover(profile, effort: effort)
        }
    }

    private func reasoningPopover(_ profile: ModelProfile, effort: ReasoningEffort) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack {
                    Text("思考强度")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("等级同时影响上下文预算与工具步数")
                        .font(.system(size: 8.5))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                ForEach(profile.availableReasoningEfforts) { level in
                    reasoningLevelCard(profile, level: level, selected: level == effort)
                }
                Text("当前上游仅接受 high/max：轻度/中映射为 high，最高/Ultra 映射为 max；额外差异体现在注入上下文与工具步数。")
                    .font(.system(size: 8.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .frame(width: 330, height: 520)
        .background(CodexTheme.background)
    }

    private func reasoningLevelCard(_ profile: ModelProfile, level: ReasoningEffort, selected: Bool) -> some View {
        let index = Double(profile.availableReasoningEfforts.firstIndex(of: level) ?? 0)
        let count = Double(max(1, profile.availableReasoningEfforts.count - 1))
        let tint: Color = level == .ultra ? Color(red: 0.55, green: 0.36, blue: 0.98) : CodexTheme.accent
        return VStack(spacing: 7) {
            HStack {
                Image(systemName: "bolt")
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? tint : CodexTheme.tertiary)
                Spacer()
                Button {
                    agentStore.updateReasoningEffort(level, for: profile)
                } label: {
                    HStack(spacing: 3) {
                        Text(level.title).font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 7))
                    }
                    .foregroundStyle(selected ? tint : CodexTheme.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    agentStore.updateReasoningEffort(.high, for: profile)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .buttonStyle(.plain)
                .help("重置为高")
            }
            Text(profile.displayName ?? profile.name)
                .font(.system(size: 9.5))
                .foregroundStyle(CodexTheme.secondary)
            Slider(
                value: Binding(
                    get: { index },
                    set: { newValue in
                        let levels = profile.availableReasoningEfforts
                        let position = min(max(Int(newValue.rounded()), 0), levels.count - 1)
                        agentStore.updateReasoningEffort(levels[position], for: profile)
                    }
                ),
                in: 0...count,
                step: 1
            )
            .tint(tint)
            .accessibilityLabel("思考程度：\(level.title)")
            Text(levelHelp(level))
                .font(.system(size: 8.5))
                .foregroundStyle(CodexTheme.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(selected ? tint.opacity(0.08) : CodexTheme.subtleFill.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(selected ? tint.opacity(0.45) : CodexTheme.border.opacity(0.6))
        }
    }

    private func levelHelp(_ level: ReasoningEffort) -> String {
        switch level {
        case .off: "关闭扩展思考 · 约 12k 字符上下文 · 6 步"
        case .light: "快速答疑与简单问题 · 约 12k 字符 · 6 步"
        case .medium: "日常分析与摘要 · 约 20k 字符 · 8 步"
        case .high: "复杂研究与 Agent · 约 32k 字符 · 12 步"
        case .max: "极难问题与多步证据 · 约 48k 字符 · 16 步"
        case .highest: "更大上下文与更多工具步骤 · 约 64k 字符 · 20 步"
        case .ultra: "最大研究上下文与步骤预算 · 约 96k 字符 · 24 步"
        }
    }
}
