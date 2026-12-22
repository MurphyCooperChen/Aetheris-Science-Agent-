import SwiftUI

struct AgentPlanCard: View {
    let plan: AgentPlan
    let steps: [AgentTaskStep]
    let isRunning: Bool
    let onSave: (AgentPlan) -> Void
    var onGenerateCanvas: (() async throws -> UUID?)?
    var onLocateNode: ((UUID) -> Void)?

    @State private var editing = false
    @State private var draft: AgentPlan
    @State private var errorMessage: String?
    @State private var showingCanvasConfirmation = false
    @State private var isGeneratingCanvas = false
    @State private var canvasMessage: String?

    init(
        plan: AgentPlan,
        steps: [AgentTaskStep],
        isRunning: Bool,
        onSave: @escaping (AgentPlan) -> Void,
        onGenerateCanvas: (() async throws -> UUID?)? = nil,
        onLocateNode: ((UUID) -> Void)? = nil
    ) {
        self.plan = plan
        self.steps = steps
        self.isRunning = isRunning
        self.onSave = onSave
        self.onGenerateCanvas = onGenerateCanvas
        self.onLocateNode = onLocateNode
        _draft = State(initialValue: plan)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "list.bullet.clipboard")
                    .foregroundStyle(CodexTheme.accent)
                Text("任务计划")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("v\(plan.revision)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
                if onGenerateCanvas != nil, !editing {
                    Button(isGeneratingCanvas ? "生成中…" : "生成到画布") {
                        showingCanvasConfirmation = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .disabled(isRunning || isGeneratingCanvas)
                    .help("为尚未映射的步骤新增 Agent 分析节点和依赖边；写入前再次确认")
                }
                Button(editing ? "取消" : "编辑") {
                    if editing { draft = plan }
                    editing.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .disabled(isRunning || isGeneratingCanvas)
            }

            if editing {
                editView
            } else {
                ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: symbol(for: step))
                            .font(.system(size: 10))
                            .foregroundStyle(color(for: step))
                            .frame(width: 15, height: 15)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text("\(index + 1). \(step.title)")
                                    .font(.system(size: 10.5, weight: .medium))
                                if step.risk == .high || step.requiresApproval {
                                    Text("需审批")
                                        .font(.system(size: 8))
                                        .foregroundStyle(CodexTheme.orange)
                                }
                                if !step.dependsOn.isEmpty {
                                    Text("依赖 \(step.dependsOn.count) 步")
                                        .font(.system(size: 8))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                            }
                            if !step.instruction.isEmpty {
                                Text(step.instruction)
                                    .font(.system(size: 9))
                                    .foregroundStyle(CodexTheme.secondary)
                                    .lineLimit(2)
                            }
                            if !step.outputSummary.isEmpty {
                                Text(step.outputSummary)
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if let nodeID = step.canvasNodeID, let onLocateNode {
                            Button {
                                onLocateNode(nodeID)
                            } label: {
                                Image(systemName: "scope")
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.blue)
                            .help("在画布中定位此步骤对应的节点")
                            .disabled(isGeneratingCanvas)
                        }
                        Text(step.status.title)
                            .font(.system(size: 8.5))
                            .foregroundStyle(color(for: step))
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage).font(.system(size: 9)).foregroundStyle(.red)
            }
            if let canvasMessage {
                Text(canvasMessage).font(.system(size: 9)).foregroundStyle(CodexTheme.orange)
            }
            Text("计划用于组织步骤，不会自动批准写入、删除、命令或外发操作。")
                .font(.system(size: 8.5))
                .foregroundStyle(CodexTheme.tertiary)
        }
        .padding(12)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(CodexTheme.border) }
        .onChange(of: plan) { _, newValue in
            if !editing { draft = newValue }
        }
        .confirmationDialog(
            "将计划生成到画布？",
            isPresented: $showingCanvasConfirmation,
            titleVisibility: .visible
        ) {
            Button("确认生成缺失节点") {
                generateCanvas()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只为尚未映射的步骤新增节点与依赖边，不覆盖现有布局，也不会自动运行。写入后仍可在画布中检查和修改。")
        }
    }

    private func generateCanvas() {
        guard let onGenerateCanvas else { return }
        isGeneratingCanvas = true
        errorMessage = nil
        canvasMessage = nil
        Task { @MainActor in
            defer { isGeneratingCanvas = false }
            do {
                _ = try await onGenerateCanvas()
                canvasMessage = "已处理计划与画布映射。若有未连接依赖，请查看结果提示并在画布中手动连接。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private var editView: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("计划目标", text: $draft.goal)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 10.5))
            ForEach($draft.steps) { $step in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        TextField("步骤标题", text: $step.title)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10))
                        Picker("风险", selection: $step.risk) {
                            Text("低").tag(AgentPlanRisk.low)
                            Text("中").tag(AgentPlanRisk.medium)
                            Text("高").tag(AgentPlanRisk.high)
                        }
                        .labelsHidden()
                        .frame(width: 62)
                        Button {
                            draft.steps.removeAll { $0.id == step.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .help("删除步骤")
                    }
                    TextField("执行说明", text: $step.instruction, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 9.5))
                        .lineLimit(1...3)
                    Toggle("此步骤需要单独审批", isOn: $step.requiresApproval)
                        .font(.system(size: 9))
                }
                .padding(7)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Button("添加步骤") {
                    draft.steps.append(AgentPlanStep(title: "新步骤"))
                }
                .buttonStyle(.bordered).controlSize(.small)
                Spacer()
                Button("保存计划") { save() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    private func save() {
        do {
            let revised = draft
            let errors = AgentPlanEngine.validate(revised)
            guard errors.isEmpty else {
                errorMessage = errors.map(\.localizedDescription).joined(separator: "；")
                return
            }
            onSave(revised)
            editing = false
            errorMessage = nil
        }
    }

    private func symbol(for step: AgentPlanStep) -> String {
        switch step.status {
        case .completed: "checkmark.circle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .waitingApproval: "hourglass.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .blocked: "lock.circle"
        case .skipped: "minus.circle"
        default: "circle"
        }
    }

    private func color(for step: AgentPlanStep) -> Color {
        switch step.status {
        case .completed: CodexTheme.green
        case .running: CodexTheme.blue
        case .waitingApproval: CodexTheme.orange
        case .failed: .red
        case .blocked: CodexTheme.orange
        default: CodexTheme.tertiary
        }
    }
}

private extension AgentPlanStepStatus {
    var title: String {
        switch self {
        case .pending: "待执行"
        case .ready: "就绪"
        case .running: "执行中"
        case .waitingApproval: "待批准"
        case .completed: "完成"
        case .failed: "失败"
        case .skipped: "跳过"
        case .blocked: "受阻"
        }
    }
}
