import SwiftUI

/// 新任务入口：问题 + 授权 + 预算 + 起步模板。创建后进入任务图与执行视图。
struct MissionComposerView: View {
    let store: MissionStore?
    let projectID: UUID?
    let initialQuestion: String
    let onCancel: () -> Void
    let onCreate: (String, MissionAuthorization, MissionBudget, MissionTemplate?) -> Void

    @State private var question = ""
    @State private var authorization = MissionAuthorization()
    @State private var budget = MissionBudget()
    @State private var template: MissionTemplate? = .fullDelivery
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("从研究问题到完整交付")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(CodexTheme.text)
                    Text("Aetheris 会自动拆解任务图、检索与论证、执行代码和图表，并生成报告、网站与幻灯片。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(CodexTheme.secondary)
                }

                TextEditor(text: $question)
                    .font(.system(size: 13))
                    .frame(minHeight: 110)
                    .padding(10)
                    .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).stroke(CodexTheme.border) }
                    .overlay(alignment: .topLeading) {
                        if question.isEmpty {
                            Text("例如：实验室如何合成阿司匹林？请调研最新路线、比较证据并给出可复现实验方案。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(CodexTheme.tertiary)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                    }

                HStack(spacing: 10) {
                    Text("起步方式")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(CodexTheme.secondary)
                    Picker("", selection: $template) {
                        Text("自动规划（推荐）").tag(MissionTemplate?.none)
                        ForEach(MissionTemplate.allCases) { item in
                            Text(item.title).tag(MissionTemplate?.some(item))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                    Spacer()
                    Button(showAdvanced ? "收起授权与预算" : "授权与预算") { showAdvanced.toggle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(CodexTheme.accent)
                }

                if showAdvanced {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("任务级授权（运行中不再逐项打断）")
                            .font(.system(size: 10.5, weight: .semibold))
                        Toggle("文献检索（Crossref 公开题录）", isOn: $authorization.literatureSearch)
                        Toggle("把结论追加到项目笔记", isOn: $authorization.writeNotes)
                        Toggle("既有数据集统计分析", isOn: $authorization.existingDataAnalysis)
                        Toggle("执行生成的研究代码（沙箱内、默认禁网）", isOn: $authorization.executeCode)
                        Toggle("允许代码联网（需单独谨慎开启）", isOn: $authorization.networkForCode)
                            .disabled(!authorization.executeCode)
                        Divider()
                        HStack {
                            Text("最大模型调用次数（安全上限；不设总运行时长）")
                            Stepper("\(budget.maxModelCalls)", value: $budget.maxModelCalls, in: 10...1_000, step: 10)
                                .frame(width: 140)
                        }
                    }
                    .font(.system(size: 10.5))
                    .padding(14)
                    .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
                }

                HStack {
                    Button("取消", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button {
                        budget.maxCost = nil
                        onCreate(question.trimmingCharacters(in: .whitespacesAndNewlines), authorization, budget, template)
                    } label: {
                        Label("创建并开始", systemImage: "arrow.right.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }

                if let store, let error = store.lastError {
                    Text(error).font(.system(size: 10)).foregroundStyle(.red)
                }
            }
            .padding(36)
            .frame(maxWidth: 820)
        }
        .onAppear { question = initialQuestion }
    }
}

// 旧的“选择交付物”整页确认已下线：交付格式由用户提示词决定。
// 该类型保留给旧快照/测试引用，不再出现在任何导航路径。
struct GoalDeliveryConfirmationView: View {
    let question: String
    @Binding var selection: MissionDeliverableSelection
    let onStart: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("这次需要交付什么？")
                    .font(.system(size: 21, weight: .semibold))
                Text(question)
                    .font(.system(size: 11.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)

                Label("证据链、真实引用与核验状态会随研究自动保留，无需选择。", systemImage: "checkmark.shield.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(CodexTheme.selectedWeak, in: RoundedRectangle(cornerRadius: 7))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                    ForEach(MissionDeliverable.allCases) { item in
                        let enabled = selection.items.contains(item)
                        Button {
                            if enabled { selection.items.remove(item) } else { selection.items.insert(item) }
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 13))
                                    .frame(width: 20, height: 20)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.system(size: 11.5, weight: .medium))
                                    Text(item.detail).font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(enabled ? CodexTheme.accent : CodexTheme.tertiary)
                            }
                            .padding(12)
                            .background(enabled ? CodexTheme.selectedWeak : CodexTheme.subtleFill,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(enabled ? CodexTheme.accent.opacity(0.45) : CodexTheme.border)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityValue(enabled ? "已选择" : "未选择")
                    }
                }

                Text("未选择的报告、网站、幻灯片或代码归档不会生成文件；检索记录、证据矩阵、引用与必要计算仍会自动完成。")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.tertiary)
                HStack {
                    Button("返回修改问题", action: onCancel).buttonStyle(.plain)
                    Spacer()
                    Button {
                        if selection.items.isEmpty { selection.items.insert(.report) }
                        onStart()
                    } label: {
                        Label("开始自动研究", systemImage: "arrow.right.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(38)
            .frame(maxWidth: 860)
        }
    }
}

/// 已创建 Mission 的主视图：任务清单 + DAG 概览 + 暂停/继续/停止。
/// 右侧任务面板复用的进度区：阶段 / 动态 / 产物。
/// 主对话保持为对话，不在这里重复渲染聊天气泡。
struct MissionProgressSections: View {
    let mission: ResearchMission
    let runner: MissionRunner?
    let store: MissionStore?
    var onStop: () -> Void
    var onRetry: () -> Void
    var onOpenGraph: (() -> Void)?
    var contextPacket: AgentContextPacket? = nil

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mission.question)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(5)
                        .textSelection(.enabled)
                    Text("\(mission.status.displayName) · \(mission.tasks.count) 个阶段 · 模型 \(mission.usage.modelCalls) 次")
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.secondary)
                }

                HStack(spacing: 6) {
                    if mission.workflowID != nil {
                        Button("打开画布", action: { onOpenGraph?() })
                            .controlSize(.small)
                    }
                    if mission.status == .running || mission.status == .planning {
                        Button("停止", action: onStop).controlSize(.small)
                    }
                    if mission.status == .failed || mission.status == .waiting {
                        Button("继续", action: onRetry)
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }

                if let reason = mission.pauseReason {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(reason.displayName, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(CodexTheme.orange)
                        Text(mission.pauseMessage ?? "")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                }

                MissionOverviewSections(mission: mission, onOpenArtifacts: {
                    NotificationCenter.default.post(name: .researchOSShowMissionArtifacts, object: nil)
                })
            }
            .padding(14)
        }
    }
}

private struct MissionContextPanel: View {
    let mission: ResearchMission
    var packet: AgentContextPacket?
    @Environment(AgentStore.self) private var agentStore

    private var profile: ModelProfile? { agentStore.selectedProfile }
    private var window: Int { max(profile?.contextWindowTokens ?? 64_000, 1) }

    private var segments: [(name: String, tokens: Int, color: Color)] {
        if let packet {
            let groups: [(String, [String], Color)] = [
                ("系统规则", ["system", "node.rules", "node.metadata"], CodexTheme.secondary),
                ("项目资源", ["resources"], CodexTheme.blue),
                ("任务与记忆", ["mission"], CodexTheme.green),
                ("证据与上游", ["upstream"], CodexTheme.green),
                ("画布引用", ["canvas"], CodexTheme.accent),
                ("本轮输入", ["user", "instruction"], CodexTheme.orange)
            ]
            let result: [(name: String, tokens: Int, color: Color)] = groups.map { name, prefixes, color in
                let chars = packet.blocks.filter { block in prefixes.contains { block.id.hasPrefix($0) } }
                    .reduce(0) { $0 + $1.content.count }
                return (name, chars == 0 ? 0 : max(1, chars / 2), color)
            }
            let used = result.reduce(0, { $0 + $1.tokens })
            return result + [("剩余可用", max(0, window - used), CodexTheme.border)]
        }
        let effort = profile?.reasoningEffort ?? .high
        let contextLimit = min(window, Int(Double(window) * Double(effort.contextCharacterBudget) / 96_000.0))
        let question = mission.question.count / 2
        let stages = mission.tasks.reduce(0) { $0 + $1.title.count + $1.instruction.count } / 2
        let events = mission.events.suffix(20).reduce(0) { $0 + $1.title.count + $1.detail.count } / 2
        let artifacts = mission.artifacts.count * 24
        let memory = 2_000
        let evidence = 3_000
        let used = min(contextLimit, question + stages + events + artifacts + memory + evidence)
        let history = max(0, used - question - stages - events - artifacts - memory - evidence)
        return [
            ("问题与对话", question + history, CodexTheme.accent),
            ("阶段与指令", stages, CodexTheme.blue),
            ("执行动态", events, CodexTheme.orange),
            ("证据与记忆", evidence + memory, CodexTheme.green),
            ("产物索引", artifacts, Color.purple),
            ("剩余可用", max(0, window - used), CodexTheme.border)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("技能使用")
                .font(.system(size: 10.5, weight: .semibold))
            if mission.skillUsage.isEmpty {
                Text("执行节点到达终态后，这里按实际类型统计文献检索、证据核验、代码、导出等技能。")
                    .font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(mission.skillUsage) { skill in
                        HStack {
                            Text(skill.name).font(.system(size: 10))
                            Spacer()
                            Text("\(skill.count) 次").font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(CodexTheme.secondary)
                        }
                    }
                }
            }

            Divider().overlay(CodexTheme.border)

            VStack(alignment: .leading, spacing: 5) {
                Text("上下文组成")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("按 \(profile?.displayName ?? profile?.name ?? "当前模型") 的 \(window.formatted()) tokens 窗口估算；切换思考等级会改变注入预算。")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
            }

            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        let total = max(segments.reduce(0) { $0 + $1.tokens }, 1)
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: max(2, geometry.size.width * CGFloat(segment.tokens) / CGFloat(total)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 10)

            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                HStack(spacing: 7) {
                    Circle().fill(segment.color).frame(width: 6, height: 6)
                    Text(segment.name).font(.system(size: 9.5))
                    Spacer()
                    Text("\(segment.tokens.formatted()) · \(Int((Double(segment.tokens) / Double(window) * 100).rounded()))%")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.tertiary)
                }
            }
            Text("占比以模型完整上下文窗口为分母；字符数按约 2 字符/token 估算，精确值以服务商 usage 为准。")
                .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
        }
        .padding(11)
        .background(CodexTheme.subtleFill.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MissionOverviewSections: View {
    let mission: ResearchMission
    var onOpenArtifacts: () -> Void

    private var currentTask: MissionTask? {
        mission.tasks.first { $0.status == .running || $0.status == .waiting }
            ?? mission.tasks.first { $0.status == .pending }
            ?? mission.tasks.last
    }

    private var attention: [MissionEvent] {
        mission.events.suffix(30).filter {
            $0.kind.contains("failed") || $0.kind.contains("error") || $0.kind.contains("approval")
        }.suffix(3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let currentTask {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前阶段").font(.system(size: 9, weight: .semibold)).foregroundStyle(CodexTheme.tertiary)
                    Text(currentTask.title).font(.system(size: 11, weight: .medium))
                    Text(currentTask.status.displayName).font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
            }
            MissionTokenUsageCard(usage: mission.usage)
            if !attention.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("需要关注").font(.system(size: 9, weight: .semibold)).foregroundStyle(CodexTheme.orange)
                    ForEach(attention) { event in
                        Text(event.title).font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                            .lineLimit(2)
                    }
                }
            }
            Button(action: onOpenArtifacts) {
                HStack {
                    Label("产物与文件", systemImage: "shippingbox")
                        .font(.system(size: 10, weight: .medium))
                    Spacer()
                    Text("\(mission.artifacts.count) 个").font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                    Image(systemName: "chevron.right").font(.system(size: 7))
                }
                .padding(10)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            Text("最近动态").font(.system(size: 9, weight: .semibold)).foregroundStyle(CodexTheme.tertiary)
            MissionActivityList(events: Array(mission.events.suffix(4)))
        }
    }
}

private struct MissionTokenUsageCard: View {
    let usage: MissionUsage

    private func compact(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1fK", Double(value) / 1_000)
        }
        return value.formatted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Tokens 累计", systemImage: "number")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
                Text("估算")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(CodexTheme.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(CodexTheme.faintFill, in: Capsule())
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("≈\(compact(usage.estimatedTotalTokens))")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(CodexTheme.text)
                Text("tokens")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
                Text("\(usage.modelCalls) 次调用")
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.secondary)
            }
            Text("输入 ≈\(compact(usage.estimatedInputTokens)) · 输出 ≈\(compact(usage.estimatedOutputTokens))")
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundStyle(CodexTheme.secondary)
            Text("按约 3 字符/token 估算，仅用于观察任务量级；真实用量以服务商返回为准。")
                .font(.system(size: 8))
                .foregroundStyle(CodexTheme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tokens 累计估算，输入约 \(usage.estimatedInputTokens)，输出约 \(usage.estimatedOutputTokens)，模型调用 \(usage.modelCalls) 次")
    }
}

private struct MissionActivityList: View {
    let events: [MissionEvent]
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if events.isEmpty {
                Text("暂无执行动态。模型规划、节点状态、错误与产物事件会显示在这里。")
                    .font(.system(size: 10.5)).foregroundStyle(CodexTheme.tertiary)
            }
            ForEach(events.suffix(300).reversed()) { event in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(event.title).font(.system(size: 10.5, weight: .medium))
                        Spacer()
                        Text(event.date, style: .relative).font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    }
                    if !event.detail.isEmpty {
                        Text(event.detail).font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                            .lineLimit(6).textSelection(.enabled)
                    }
                }
                .padding(10)
                .background(CodexTheme.subtleFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

private struct MissionArtifactList: View {
    let mission: ResearchMission
    let store: MissionStore?
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if mission.artifacts.isEmpty {
                Text("任务产物会在执行过程中登记；报告、证据、网站、幻灯片和代码包可直接从这里打开。")
                    .font(.system(size: 10.5)).foregroundStyle(CodexTheme.tertiary)
            }
            ForEach(mission.artifacts) { artifact in
                Button {
                    guard let directory = try? store?.directory(for: mission) else { return }
                    let url = directory.appendingPathComponent(artifact.relativePath)
                    NSWorkspace.shared.open(url)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: artifact.kind == "pdf" ? "doc.richtext" : "doc.text")
                            .frame(width: 18).foregroundStyle(CodexTheme.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artifact.name).font(.system(size: 10.5)).lineLimit(1)
                            Text(artifact.relativePath).font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(CodexTheme.tertiary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right.square").font(.system(size: 9))
                    }
                    .padding(9)
                    .background(CodexTheme.subtleFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct MissionGraphOverview: View {
    let tasks: [MissionTask]
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 18) {
                ForEach(Array(MissionGraphBuilder.levels(tasks).enumerated()), id: \.offset) { _, level in
                    VStack(spacing: 10) {
                        ForEach(level) { task in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(task.title, systemImage: task.kind.symbol)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(2)
                                Text(task.status.displayName)
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(CodexTheme.tertiary)
                            }
                            .frame(width: 150, alignment: .leading)
                            .padding(9)
                            .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8).stroke(statusColor(task.status).opacity(0.6), lineWidth: 1)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func statusColor(_ status: MissionTaskStatus) -> Color {
        switch status {
        case .succeeded, .cached: CodexTheme.green
        case .running: CodexTheme.accent
        case .waiting: CodexTheme.orange
        case .failed: .red
        default: CodexTheme.border
        }
    }
}

private struct MissionTaskRow: View {
    let task: MissionTask
    var compact = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: task.kind.symbol)
                .frame(width: 18)
                .foregroundStyle(CodexTheme.secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(task.title).font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(task.status.displayName).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                }
                if !compact {
                    Text(task.instruction).font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary).lineLimit(2)
                }
                if let error = task.errorSummary, !error.isEmpty {
                    Text(error).font(.system(size: 9)).foregroundStyle(.red).lineLimit(2)
                }
                if !task.outputFiles.isEmpty {
                    Text("产物 \(task.outputFiles.count) 个 · \(task.outputFiles.prefix(3).joined(separator: ", "))")
                        .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary).lineLimit(1)
                }
            }
        }
        .padding(10)
        .background(CodexTheme.subtleFill.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }
}
