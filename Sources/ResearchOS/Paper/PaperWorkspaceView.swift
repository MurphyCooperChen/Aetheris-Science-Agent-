import SwiftUI

struct PaperWorkspaceView: View {
    @Bindable var store: PaperStore
    let paperID: UUID
    var onOpenMission: ((UUID) -> Void)?
    var onOpenCanvas: (() -> Void)?
    var canOpenCanvas = false
    var canvasUnavailableReason = "启动一个论文节点任务后，可在画布中查看执行依赖。"
    var onStartMission: ((String) -> Void)?

    @State private var selectedStage: PaperStage = .conception
    @State private var gateComment = ""
    @State private var showingNewPaper = false
    @State private var newTitle = ""
    @State private var newType: PaperResearchType = .experiment
    @State private var showingReviewImport = false
    @State private var reviewText = ""
    @State private var showAllGateChecks = false
    @State private var expandedGroups: Set<String> = []
    @State private var selectedClaimID: UUID?
    @State private var selectedSectionID: UUID?
    @State private var sectionHeading = ""
    @State private var sectionContent = ""
    @State private var sectionChangeSummary = ""
    @State private var editorRevisionID: UUID?
    @State private var activeDecision: DecisionPrompt?
    @State private var pendingSupplementRequestID: UUID?

    private struct DecisionPrompt: Identifiable {
        let id: UUID
        let gate: PaperGateID
        let checkID: UUID
        let decision: GateAutomaticResult
    }

    private var paper: ResearchPaper? { store.paper(id: paperID) }

    var body: some View {
        Group {
            if let paper {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        header(paper)
                        stageStrip(paper)
                        nextStepCard(paper)
                        if let gate = currentGate(paper) {
                            gateCard(gate, paper: paper)
                        }
                        nodesCard(paper)
                        stageEditor(paper)
                        artifactsCard(paper)
                        submissionsCard(paper)
                    }
                    .padding(24)
                    .frame(maxWidth: 980, alignment: .leading)
                }
                .background(CodexTheme.background)
                .sheet(isPresented: $showingNewPaper) { newPaperSheet }
                .sheet(isPresented: $showingReviewImport) { reviewImportSheet }
                .sheet(item: $activeDecision) { prompt in
                    gateDecisionSheet(prompt)
                }
                .onChange(of: paper.activeMissionID) { _, missionID in
                    guard let requestID = pendingSupplementRequestID, let missionID else { return }
                    var updated = paper
                    do {
                        try PaperExperimentEngine.attachMission(requestID: requestID, missionID: missionID, paper: &updated)
                        store.upsert(updated)
                        pendingSupplementRequestID = nil
                    } catch { store.lastError = error.localizedDescription }
                }
            } else {
                ContentUnavailableView("论文不存在", systemImage: "doc.text", description: Text("该论文可能已被删除。"))
            }
        }
    }

    private func header(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SCI 研究全流程")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(CodexTheme.accent)
                Spacer()
                Button("新建论文") { showingNewPaper = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .accessibilityLabel("新建论文")
                    .accessibilityIdentifier("paper.workspace.new")
                Button("执行画布") { onOpenCanvas?() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .disabled(!canOpenCanvas)
                    .help(canOpenCanvas ? "在画布中打开当前任务图" : canvasUnavailableReason)
                    .accessibilityIdentifier("paper.workspace.canvas")
            }
            if paper.isReadOnlyPublished {
                Text(paper.title).font(.system(size: 23, weight: .semibold))
            } else {
                TextField("论文工作标题", text: titleBinding(paper))
                    .textFieldStyle(.plain)
                    .font(.system(size: 23, weight: .semibold))
            }
            HStack(spacing: 10) {
                Text(paper.isReadOnlyPublished ? "已发表 · 归档冻结" : paper.researchType.title)
                Text("·")
                Text(paper.currentStage.title)
                Text("·")
                Text("\(paper.missionIDs.count) 轮 Mission")
                Text("·")
                Text("\(paper.artifacts.count) 个版本")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(CodexTheme.secondary)
        }
    }

    private func stageStrip(_ paper: ResearchPaper) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(PaperStage.allCases) { stage in
                    let record = paper.stageRecord(stage)
                    Button {
                        selectedStage = stage
                        showAllGateChecks = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(stage.phaseNumber). \(stage.title)")
                                .font(.system(size: 10, weight: selectedStage == stage ? .semibold : .regular))
                            Text(record?.status.title ?? "未开始")
                                .font(.system(size: 8.5))
                                .foregroundStyle(statusColor(record?.status ?? .notStarted))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(selectedStage == stage ? CodexTheme.selectedWeak : CodexTheme.faintFill,
                                   in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(selectedStage == stage ? CodexTheme.accent.opacity(0.5) : CodexTheme.border)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func nextStepCard(_ paper: ResearchPaper) -> some View {
        let gate = currentGate(paper)
        let unresolved = gate?.checks.filter {
            $0.effectiveResult == .fail
                || ($0.effectiveResult == .unavailable && !$0.hasCurrentHumanDecision
                    && !$0.evidenceRefs.contains { !$0.hasPrefix("structured://") && !$0.hasPrefix("relevance://") })
        }.count ?? 0
        let candidates = paper.stageRecord(selectedStage)?.artifactIDs.count ?? 0
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.right.circle.fill").foregroundStyle(CodexTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("下一步：\(PaperMemory.nextAction(paper))")
                    .font(.system(size: 10.5, weight: .medium))
                Text("本阶段候选产物 \(candidates) 个；待处理阻塞/未核验检查 \(unresolved) 项。Mission 成功不会自动通过质量门。")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.secondary)
            }
            Spacer()
        }
        .padding(11)
        .background(CodexTheme.selectedWeak, in: RoundedRectangle(cornerRadius: 9))
    }

    private func currentGate(_ paper: ResearchPaper) -> PaperGateRecord? {
        let gates = PaperGateID.allCases.filter { $0.stage == selectedStage }
        return gates.compactMap { paper.gate($0) }.first
    }

    private func gateCard(_ gate: PaperGateRecord, paper: ResearchPaper) -> some View {
        let groups = PaperGateDecisionEngine.groups(for: gate.gateID, paper: paper)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(gate.gateID.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(gate.decision.title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(gate.decision == .approved ? CodexTheme.green : CodexTheme.orange)
            }
            Text("以下 \(groups.count) 个决策组覆盖全部 \(gate.checks.count) 条原始检查；自动结果不代签，失败始终展开。")
                .font(.system(size: 9.5))
                .foregroundStyle(CodexTheme.secondary)

            ForEach(groups) { group in
                DisclosureGroup(isExpanded: groupExpansion(group)) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(group.checks) { check in
                            gateCheckRow(check, gate: gate, paper: paper)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 7) {
                        Text(group.title).font(.system(size: 10, weight: .medium))
                        if group.hasFailure {
                            Text("含失败").font(.system(size: 8)).foregroundStyle(.red)
                        } else if group.hasUnresolved {
                            Text("待核验").font(.system(size: 8)).foregroundStyle(CodexTheme.orange)
                        }
                        Spacer()
                        if group.foldedCheckCount > 0 && !expandedGroups.contains(group.id) && !group.hasFailure {
                            Text("已折叠 \(group.foldedCheckCount) 条衍生检查")
                                .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary)
                        }
                    }
                }
                .padding(8)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 7))
            }

            if !paper.isReadOnlyPublished {
            TextField("整门意见：可补充共同理由；逐条警告/NA 理由会单独保留", text: $gateComment, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 10.5))
                .lineLimit(2...5)
                .padding(9)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }

            HStack(spacing: 8) {
                Button("人工批准整门") { approve(gate) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityIdentifier("paper.gate.approve.\(gate.gateID.rawValue)")
                Button("退回修改") { requestChanges(gate) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityIdentifier("paper.gate.reject.\(gate.gateID.rawValue)")
                if selectedStage == .design {
                    Button("预结果不支持，改假说/方案") { reopenForPivot(paper) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
            }
            if let error = store.lastError {
                Text(error).font(.system(size: 9)).foregroundStyle(.red).lineLimit(3)
            }
        }
        .padding(13)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(CodexTheme.border) }
        .onAppear {
            if let failed = groups.first(where: \.hasFailure) { expandedGroups.insert(failed.id) }
        }
    }

    private func groupExpansion(_ group: PaperDecisionGroup) -> Binding<Bool> {
        Binding(
            get: { expandedGroups.contains(group.id) || group.hasFailure || showAllGateChecks },
            set: { expanded in
                if expanded { expandedGroups.insert(group.id) } else { expandedGroups.remove(group.id) }
            }
        )
    }

    private func gateCheckRow(_ check: GateCheck, gate: PaperGateRecord, paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 7) {
                Circle().fill(checkColor(check.effectiveResult)).frame(width: 6, height: 6).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(check.title).font(.system(size: 9.5))
                    if !check.detail.isEmpty {
                        Text(check.detail).font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    }
                    if !check.evidenceRefs.isEmpty {
                        Text("证据 \(check.evidenceRefs.count) 条 · \(check.evidenceRefs.prefix(2).joined(separator: " / "))")
                            .font(.system(size: 7.5)).foregroundStyle(CodexTheme.tertiary).lineLimit(2)
                    }
                    if !check.humanReason.isEmpty {
                        Text("理由：\(check.humanReason) · \(check.decidedBy.isEmpty ? "旧记录" : check.decidedBy)")
                            .font(.system(size: 8)).foregroundStyle(CodexTheme.secondary)
                    }
                    if check.humanDecisionStaleAt != nil {
                        Text("依赖已变化，旧结论需重新核验：\(check.humanDecisionStaleReason)")
                            .font(.system(size: 8)).foregroundStyle(.red)
                    }
                }
                Spacer()
                Text(check.effectiveResult.humanTitle)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(checkColor(check.effectiveResult))
            }
            if !paper.isReadOnlyPublished {
                HStack(spacing: 6) {
                    decisionButton("通过", result: .pass, check: check, gate: gate)
                    decisionButton("警告", result: .warn, check: check, gate: gate)
                    decisionButton("失败", result: .fail, check: check, gate: gate)
                    decisionButton("N/A", result: .notApplicable, check: check, gate: gate)
                }
                .buttonStyle(.bordered).controlSize(.mini)
            }
        }
        .padding(6)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5))
    }

    private func decisionButton(_ title: String, result: GateAutomaticResult, check: GateCheck, gate: PaperGateRecord) -> some View {
        Button(title) {
            if result == .pass {
                decideCheck(check, gate: gate, result: result, reason: "人工核对通过")
            } else {
                activeDecision = DecisionPrompt(id: check.id, gate: gate.gateID, checkID: check.id, decision: result)
            }
        }
    }

    private func gateDecisionSheet(_ prompt: DecisionPrompt) -> some View {
        DecisionReasonSheet(
            title: "\(prompt.decision.humanTitle)需要理由",
            message: "理由、核验人和时间会写入审计。失败阻断整门；节点级 N/A 请在节点卡片设置。",
            requireReason: prompt.decision != .pass
        ) { reason, reviewer in
            guard var updated = paper else { return }
            do {
                try PaperLifecycleEngine.decideCheck(
                    checkID: prompt.checkID, gate: prompt.gate,
                    decision: prompt.decision, reason: reason,
                    decidedBy: reviewer, paper: &updated
                )
                store.upsert(updated)
                activeDecision = nil
            } catch { store.lastError = error.localizedDescription }
        } onCancel: { activeDecision = nil }
    }

    private func nodesCard(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(selectedStage.title) · \(PaperNodeCatalog.nodes(in: selectedStage).count) 个节点")
                .font(.system(size: 12, weight: .semibold))
            ForEach(PaperNodeCatalog.nodes(in: selectedStage)) { node in
                let progress = paper.stageRecord(selectedStage)?.nodeProgress[node.id]
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        labeled("输入", node.inputSummary)
                        labeled("产物", node.outputSummary)
                        labeled("Agent", node.agentCapabilities)
                        labeled("人工责任", node.humanResponsibility)
                        ForEach(node.exitChecks, id: \.self) { check in
                            Text("✓ \(check)").font(.system(size: 9)).foregroundStyle(CodexTheme.secondary)
                        }
                        if let reason = progress?.relevanceReason, !reason.isEmpty {
                            labeled("裁剪理由", reason)
                        }
                        HStack(spacing: 7) {
                            Button(progress?.relevance == .notApplicable ? "恢复为必需并重新核验" : "设为不适用（需理由）") {
                                changeRelevance(node, paper: paper)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(paper.isReadOnlyPublished)
                            if progress?.relevance == .notApplicable {
                                Button("改为可选") { changeRelevance(node, relevance: .optional, paper: paper) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                            Button("让 Agent 执行此节点") { onStartMission?(node.id) }
                                .buttonStyle(.bordered).controlSize(.small)
                                .disabled(paper.isReadOnlyPublished)
                                .accessibilityLabel("让 Agent 执行 \(node.id) \(node.title)")
                                .accessibilityIdentifier("paper.node.run.\(node.id)")
                        }
                    }
                    .padding(.vertical, 5)
                } label: {
                    HStack(spacing: 8) {
                        Text(node.id).font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(CodexTheme.tertiary)
                        Text(node.title).font(.system(size: 10.5, weight: .medium))
                        Spacer()
                        Text(progress?.relevance.title ?? "included")
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.secondary)
                        Text(progress?.status.title ?? "未开始")
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                }
                .disclosureGroupStyle(.automatic)
                .padding(.vertical, 3)
            }
        }
        .padding(13)
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func stageEditor(_ paper: ResearchPaper) -> some View {
        switch selectedStage {
        case .conception:
            conceptionEditor(paper)
        case .design:
            designEditor(paper)
        case .execution:
            executionEditor(paper)
        case .storyline:
            storylineEditor(paper)
        case .internalReview:
            internalReviewEditor(paper)
        case .submission:
            submissionEditor(paper)
        case .publication:
            publicationEditor(paper)
        }
    }

    private func executionEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("N08–N11 · 数据质控、统计与图表")
            ForEach(paper.exclusions) { item in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("排除/变换：\(item.target)").font(.system(size: 10, weight: .medium))
                        Text(item.reason).font(.system(size: 9)).foregroundStyle(CodexTheme.secondary)
                        Text(item.approvedByHuman ? "已由你批准 · \(item.approvedAt?.formatted() ?? "")" : "待人工批准；Agent 提议不能自动排除")
                            .font(.system(size: 8.5)).foregroundStyle(item.approvedByHuman ? CodexTheme.green : CodexTheme.orange)
                    }
                    Spacer()
                    if !item.approvedByHuman {
                        Button("批准排除") { approveExclusion(item, paper: paper) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            HStack {
                Button("登记原始数据/实验记录") { registerRawData(paper) }
                Button("登记异常/排除及理由") { addExclusion(paper) }
            }
            .buttonStyle(.bordered).controlSize(.small)

            if let raw = paper.artifacts.filter({ $0.role == .rawData }).suffix(5).reversed().first {
                Text("原始数据：\(raw.title) v\(raw.version) · \(raw.sha256.prefix(16))… · \(raw.isFrozen ? "只读冻结" : "只读登记")")
                    .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
            }

            ForEach(paper.statisticalResults.prefix(8)) { result in
                Text("统计：\(result.questionOrEndpoint) · n=\(result.sampleSize.isEmpty ? "待补" : result.sampleSize) · CI=\(result.confidenceInterval.isEmpty ? "待补" : result.confidenceInterval)")
                    .font(.system(size: 9.5))
            }
            Button("登记统计结果") { addStatisticalResult(paper) }
                .buttonStyle(.bordered).controlSize(.small)

            ForEach(paper.figureChecks) { check in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(check.title).font(.system(size: 10))
                        Text("n：\(check.sampleSize.isEmpty ? "缺" : check.sampleSize)；误差：\(check.errorDefinition.isEmpty ? "缺" : check.errorDefinition)；单位：\(check.unitsAndAxes.isEmpty ? "缺" : check.unitsAndAxes)")
                            .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    }
                    Spacer()
                    if check.humanApproved {
                        Text("已核查").font(.system(size: 8.5)).foregroundStyle(CodexTheme.green)
                    } else {
                        Button("核查图表") { approveFigure(check, paper: paper) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Button("登记图表检查项") { addFigureCheck(paper) }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(12)
    }

    private func storylineEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("N12–N15 · Storyline、稿件、主张与引文")
            if let storyline = paper.storylines.last {
                Text(storyline.problem.isEmpty ? "尚未记录 Storyline" : storyline.problem)
                    .font(.system(size: 10.5))
                Text("证据：\(storyline.evidence.isEmpty ? "待补充" : storyline.evidence)")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.secondary)
                Text(storyline.confirmedByHuman ? "主线已由你确认" : "主线尚未由你确认")
                    .font(.system(size: 8.5)).foregroundStyle(storyline.confirmedByHuman ? CodexTheme.green : CodexTheme.orange)
            }
            HStack {
                Button(paper.storylines.isEmpty ? "填写 Storyline" : "更新 Storyline") { editStoryline(paper) }
                if var storyline = paper.storylines.last, !storyline.confirmedByHuman {
                    Button("确认叙事与主张边界") {
                        var updated = paper
                        storyline.confirmedByHuman = true
                        if let index = updated.storylines.firstIndex(where: { $0.id == storyline.id }) {
                            updated.storylines[index] = storyline
                        }
                        updated.auditEvents.append(PaperAuditEvent(kind: "storyline_confirmed", title: "用户确认 Storyline"))
                        store.upsert(updated)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }

            manuscriptEditor(paper)
            Button("新建稿件版本") { createManuscriptRevision(paper) }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(paper.isReadOnlyPublished)

            let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: paper.bibliography)
            if issues.isEmpty {
                Text("引文审计：当前未发现缺失、孤引、未核验或矛盾证据。")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.green)
            } else {
                Text("引文/证据问题 \(issues.count) 项")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(CodexTheme.orange)
                ForEach(issues.prefix(12)) { issue in
                    Text("• \(issue.message)").font(.system(size: 8.5)).foregroundStyle(CodexTheme.secondary)
                }
            }
            Button("登记文献条目") { addBibliography(paper) }
                .buttonStyle(.bordered).controlSize(.small)

            Divider()
            Text("主张—证据—稿件定位").font(.system(size: 10, weight: .semibold))
            if paper.claims.isEmpty {
                Text("尚未登记 Claim。每个核心结论应关联证据、图表和稿件段落；模型生成的主张默认 candidate。")
                    .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
            }
            ForEach(paper.claims) { claim in
                Button {
                    selectedClaimID = claim.id
                } label: {
                    HStack(alignment: .top) {
                        Text(claim.text).font(.system(size: 9.5)).lineLimit(2)
                        Spacer()
                        Text("\(claim.evidenceLinks.count) 证据 · \(claim.sectionIDs.count) 段落")
                            .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary)
                        if claim.needsRecheck { Text("待复核").font(.system(size: 8)).foregroundStyle(CodexTheme.orange) }
                    }
                }
                .buttonStyle(.plain)
                .padding(6)
                .background(selectedClaimID == claim.id ? CodexTheme.selectedWeak : CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 5))
            }
            Button("登记核心主张") { addClaim(paper) }
                .buttonStyle(.bordered).controlSize(.small)
            if let claim = paper.claims.first(where: { $0.id == selectedClaimID }) {
                claimDetail(claim, paper: paper)
            }
        }
        .padding(12)
    }

    private func manuscriptEditor(_ paper: ResearchPaper) -> some View {
        let revision = PaperManuscriptEngine.currentRevision(in: paper.manuscripts.first)
        let completion = PaperManuscriptEngine.completion(paper: paper)
        return VStack(alignment: .leading, spacing: 8) {
            if let revision {
                Text("当前稿件 v\(revision.version) · \(revision.changeSummary) · 正文完成 \(completion.completedCount)/\(completion.totalSections)；空章节和模板占位不计完成")
                    .font(.system(size: 9.5))
                if let parent = revision.parentRevisionID {
                    Text("父修订：\(parent.uuidString.prefix(8)) · 保存人 \(revision.createdBy)")
                        .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(revision.sections.sorted { $0.ordinal < $1.ordinal }) { section in
                            Button(section.heading.isEmpty ? section.kind.rawValue : section.heading) {
                                selectSection(section, revision: revision)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 8.5))
                            .padding(.horizontal, 7).padding(.vertical, 5)
                            .background(selectedSectionID == section.id ? CodexTheme.selectedWeak : CodexTheme.faintFill,
                                       in: RoundedRectangle(cornerRadius: 5))
                            .overlay {
                                if section.needsRecheck {
                                    RoundedRectangle(cornerRadius: 5).stroke(CodexTheme.orange)
                                }
                            }
                        }
                    }
                }
                if let section = revision.sections.first(where: { $0.id == selectedSectionID }) ?? revision.sections.first {
                    sectionEditor(section, revision: revision, paper: paper)
                }
                let history = paper.manuscripts.first?.revisions.sorted { $0.version > $1.version } ?? []
                if history.count > 1 {
                    Text("历史修订：" + history.prefix(6).map { "v\($0.version) \($0.changeSummary)" }.joined(separator: " · "))
                        .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary).lineLimit(3)
                }
            } else {
                Text("尚未建立正式 Manuscript；普通报告不会自动冒充论文稿件。")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                Button("建立可编辑稿件") { createManuscriptRevision(paper) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(8)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
        .onAppear {
            if selectedSectionID == nil, let first = revision?.sections.first {
                selectSection(first, revision: revision!)
            }
        }
    }

    private func sectionEditor(_ section: ManuscriptSection, revision: ManuscriptRevision, paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("章节标题", text: $sectionHeading)
                .textFieldStyle(.roundedBorder).font(.system(size: 10.5))
                .disabled(paper.isReadOnlyPublished)
            TextEditor(text: $sectionContent)
                .font(.system(size: 11))
                .frame(minHeight: 150)
                .padding(4)
                .background(CodexTheme.input)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
                .disabled(paper.isReadOnlyPublished)
            if !PaperManuscriptEngine.sectionHasSubstantiveContent(section) {
                Text("当前保存内容为空或仅模板占位，不计入章节完成。")
                    .font(.system(size: 8.5)).foregroundStyle(CodexTheme.orange)
            }
            if section.needsRecheck {
                Text("待复核：\(section.recheckReason)").font(.system(size: 8.5)).foregroundStyle(.red)
            }
            TextField("本次修订摘要（保存必填，将生成新版本）", text: $sectionChangeSummary)
                .textFieldStyle(.roundedBorder).font(.system(size: 9))
                .disabled(paper.isReadOnlyPublished)
            HStack(spacing: 7) {
                Button("保存为新修订") { saveSection(section, paper: paper) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(paper.isReadOnlyPublished)
                Menu("添加锚点") {
                    Button("Claim") { addClaimAnchor(section, paper: paper) }
                    Button("引文键") { addCitationAnchor(section, paper: paper) }
                    Button("图表版本") { addFigureAnchor(section, paper: paper) }
                }
                Menu("移除锚点") {
                    ForEach(section.claimIDs, id: \.self) { id in
                        Button("移除 Claim \(id.uuidString.prefix(8))") {
                            mutateAnchor(.claim(id), remove: true, section: section, paper: paper)
                        }
                    }
                    ForEach(section.citationKeys, id: \.self) { key in
                        Button("移除引文 \(key)") {
                            mutateAnchor(.citation(key), remove: true, section: section, paper: paper)
                        }
                    }
                    ForEach(section.figureArtifactIDs, id: \.self) { id in
                        Button("移除图表 \(id.uuidString.prefix(8))") {
                            mutateAnchor(.figure(id), remove: true, section: section, paper: paper)
                        }
                    }
                }
                if section.needsRecheck { Button("人工复核完成") { recheckSection(section, paper: paper) } }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .disabled(paper.isReadOnlyPublished)

            Text("Claim \(section.claimIDs.count) · 引文 \(section.citationKeys.joined(separator: ", ")) · 图表 \(section.figureArtifactIDs.count) · 来源 \(section.sourceArtifactIDs.count)")
                .font(.system(size: 8)).foregroundStyle(CodexTheme.secondary)
            if !section.sourceArtifactIDs.isEmpty {
                Button("插入所选 Mission 产物为草稿") { insertMissionDraft(section, paper: paper) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(paper.isReadOnlyPublished)
            }
        }
        .onChange(of: section.id) { _, _ in
            sectionHeading = section.heading
            sectionContent = section.content
            editorRevisionID = revision.id
        }
        .onAppear {
            if editorRevisionID != revision.id || selectedSectionID != section.id {
                sectionHeading = section.heading
                sectionContent = section.content
                editorRevisionID = revision.id
            }
        }
    }

    private func selectSection(_ section: ManuscriptSection, revision: ManuscriptRevision) {
        selectedSectionID = section.id
        sectionHeading = section.heading
        sectionContent = section.content
        editorRevisionID = revision.id
        sectionChangeSummary = ""
    }

    private func saveSection(_ section: ManuscriptSection, paper: ResearchPaper) {
        var updated = paper
        do {
            _ = try PaperManuscriptEngine.saveSection(
                sectionID: section.id, heading: sectionHeading, content: sectionContent,
                changeSummary: sectionChangeSummary, paper: &updated
            )
            store.upsert(updated)
            sectionChangeSummary = ""
            if let current = PaperManuscriptEngine.currentRevision(in: updated.manuscripts.first),
               let newSection = current.sections.first(where: { $0.id == section.id }) {
                selectSection(newSection, revision: current)
            }
        } catch { store.lastError = error.localizedDescription }
    }

    private func addClaimAnchor(_ section: ManuscriptSection, paper: ResearchPaper) {
        let choices = paper.claims.map { "\($0.id.uuidString) · \($0.text.prefix(40))" }.joined(separator: "\n")
        promptText(title: "关联 Claim", message: "粘贴 Claim UUID。可选列表：\(choices.isEmpty ? "请先登记 Claim" : choices)", initial: "") { text in
            guard let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                store.lastError = PaperManuscriptError.invalidAnchor.localizedDescription; return
            }
            mutateAnchor(.claim(id), remove: false, section: section, paper: paper)
        }
    }

    private func addCitationAnchor(_ section: ManuscriptSection, paper: ResearchPaper) {
        promptText(title: "添加引文键", message: "必须是文献库中已存在的 citationKey；不会自动创建或核验文献。", initial: "") { text in
            mutateAnchor(.citation(text), remove: false, section: section, paper: paper)
        }
    }

    private func addFigureAnchor(_ section: ManuscriptSection, paper: ResearchPaper) {
        let figures = paper.artifacts.filter { $0.role == .figure || $0.role == .analysis }
        let choices = figures.prefix(12).map { "\($0.id.uuidString) · \($0.title) v\($0.version)" }.joined(separator: "\n")
        promptText(title: "关联图表 Artifact", message: "粘贴图表/分析产物 UUID。可选：\(choices.isEmpty ? "暂无图表产物" : choices)", initial: "") { text in
            guard let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                store.lastError = PaperManuscriptError.invalidAnchor.localizedDescription; return
            }
            mutateAnchor(.figure(id), remove: false, section: section, paper: paper)
        }
    }

    private func mutateAnchor(_ kind: PaperManuscriptEngine.AnchorKind, remove: Bool, section: ManuscriptSection, paper: ResearchPaper) {
        var updated = paper
        do {
            if remove {
                try PaperManuscriptEngine.removeAnchor(kind, sectionID: section.id, paper: &updated)
            } else {
                try PaperManuscriptEngine.addAnchor(kind, sectionID: section.id, paper: &updated)
            }
            store.upsert(updated)
        } catch { store.lastError = error.localizedDescription }
    }

    private func recheckSection(_ section: ManuscriptSection, paper: ResearchPaper) {
        promptText(title: "人工复核章节", message: "记录你核对新数据、图表和结论后的处理；只有这样才会清除待复核标记。", initial: "") { text in
            var updated = paper
            do {
                try PaperManuscriptEngine.markSectionRechecked(sectionID: section.id, reason: text, paper: &updated)
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func insertMissionDraft(_ section: ManuscriptSection, paper: ResearchPaper) {
        let sources = section.sourceArtifactIDs.compactMap { id in paper.artifacts.first { $0.id == id } }
        guard let artifact = sources.last else { return }
        promptText(title: "插入 Mission 产物草稿", message: "内容会标注来源并保持 candidate，不代表作者已定稿。可粘贴要插入的报告段落。", initial: "") { text in
            var updated = paper
            do {
                try PaperManuscriptEngine.insertMissionDraft(artifactID: artifact.id, text: text, into: section.id, paper: &updated)
                store.upsert(updated)
                if let current = PaperManuscriptEngine.currentRevision(in: updated.manuscripts.first),
                   let newSection = current.sections.first(where: { $0.id == section.id }) {
                    selectSection(newSection, revision: current)
                }
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func claimDetail(_ claim: Claim, paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("主张详情").font(.system(size: 9.5, weight: .semibold))
            Text("边界：\(claim.scope.isEmpty ? "未填写适用范围" : claim.scope) · \(claim.status)")
                .font(.system(size: 8.5)).foregroundStyle(CodexTheme.secondary)
            ForEach(claim.evidenceLinks) { link in
                Text("证据：\(link.sourceID.isEmpty ? "未登记来源" : link.sourceID) · \(link.locator) · \(link.stance.rawValue) · \(link.verifiedByHuman ? "已人工核验" : "未核验")")
                    .font(.system(size: 8.5))
                    .foregroundStyle(link.verifiedByHuman ? CodexTheme.green : CodexTheme.orange)
            }
            if claim.sectionIDs.isEmpty {
                Text("尚未定位到稿件章节。请在下方粘贴章节 ID。").font(.system(size: 8.5)).foregroundStyle(CodexTheme.orange)
            } else {
                ForEach(claim.sectionIDs, id: \.self) { sectionID in
                    let section = paper.manuscripts.flatMap(\.revisions).flatMap(\.sections).first { $0.id == sectionID }
                    Text("稿件位置：\(section?.heading ?? section?.kind.rawValue ?? "未知章节 \(sectionID.uuidString.prefix(8))")")
                        .font(.system(size: 8.5))
                }
            }
            HStack {
                Button("关联证据/章节") { linkClaim(claim, paper: paper) }
                    .buttonStyle(.bordered).controlSize(.small)
                if claim.needsRecheck {
                    Button("复核完成") { markClaimChecked(claim, paper: paper) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .padding(8)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6))
    }

    private func internalReviewEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("N16–N21 · 内审、作者确认、合规与归档")
            ForEach(paper.reviewIssues) { issue in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.title).font(.system(size: 10, weight: .medium))
                        Text(issue.detail).font(.system(size: 8.5)).foregroundStyle(CodexTheme.secondary)
                        Text("状态：\(issue.status)；处理：\(issue.resolution.isEmpty ? "未记录" : issue.resolution)")
                            .font(.system(size: 8.5)).foregroundStyle(issue.status == "open" ? CodexTheme.orange : CodexTheme.green)
                    }
                    Spacer()
                    if issue.status == "open" {
                        Button("关闭/延期") { resolveReviewIssue(issue, paper: paper) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Button("登记内审问题") { addInternalReviewIssue(paper) }
                .buttonStyle(.bordered).controlSize(.small)

            ForEach(paper.authors.sorted { $0.order < $1.order }) { author in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(author.order + 1). \(author.name.isEmpty ? "未命名作者" : author.name) · \(author.creditRoles.joined(separator: "/"))")
                        .font(.system(size: 10))
                    Text("贡献 \(author.contributionConfirmed ? "已确认" : "未确认") · 利益冲突 \(author.conflictConfirmed ? "已确认" : "未确认") · 投稿同意 \(author.submissionConsent ? "已确认" : "未确认")")
                        .font(.system(size: 8.5)).foregroundStyle(author.submissionConsent ? CodexTheme.green : CodexTheme.orange)
                    if !author.submissionConsent || !author.contributionConfirmed || !author.conflictConfirmed {
                        Button("由本人/用户登记确认") { confirmAuthor(author, paper: paper) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Button("添加作者与 CRediT 角色") { addAuthor(paper) }
                .buttonStyle(.bordered).controlSize(.small)

            ForEach(paper.complianceRecords) { record in
                HStack {
                    Text("\(record.kind)：\(record.humanConfirmed ? "已确认" : (record.notApplicableReason.isEmpty ? "待确认" : "不适用：\(record.notApplicableReason)"))")
                        .font(.system(size: 9))
                    Spacer()
                    if !record.humanConfirmed && record.notApplicableReason.isEmpty {
                        Button("确认/登记 N/A") { confirmCompliance(record, paper: paper) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Button("添加伦理/数据/利益冲突声明") { addCompliance(paper) }
                .buttonStyle(.bordered).controlSize(.small)
            Button("登记数据/代码归档") { editArchive(paper) }
                .buttonStyle(.bordered).controlSize(.small)

            Divider()
            Text("期刊规则与投稿包").font(.system(size: 10, weight: .semibold))
            ForEach(paper.journalProfiles) { journal in
                Text("\(journal.name) · IF \(journal.impactFactor) · 接收率 \(journal.acceptanceRate) · 来源 \(journal.officialURL.isEmpty ? (journal.sourceURLs.first ?? "未登记") : journal.officialURL)")
                    .font(.system(size: 8.5))
                    .foregroundStyle(journal.officialURL.isEmpty && journal.sourceURLs.isEmpty ? CodexTheme.orange : CodexTheme.secondary)
            }
            HStack {
                Button("登记期刊官方来源/指标") { addJournalProfile(paper) }
                if let submission = paper.submissions.first(where: { $0.packageArtifactID == nil }) {
                    Button("选择文件并冻结投稿包") { chooseSubmissionFiles(submission, paper: paper) }
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(12)
    }

    private func publicationEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("N28–N29 · Proof、DOI 与发表归档")
            if paper.proofItems.isEmpty {
                Text("尚未建立 Proof 核对项。请从期刊校样录入作者、单位、基金、公式、图表、参考文献等差异。")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
            }
            ForEach(paper.proofItems) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 10))
                        Text(item.resolution.isEmpty ? "尚未记录处理结果" : item.resolution)
                            .font(.system(size: 8.5)).foregroundStyle(CodexTheme.secondary)
                    }
                    Spacer()
                    if item.resolvedAt == nil {
                        Button("处理并标记完成") { resolveProof(item, paper: paper) }
                            .buttonStyle(.bordered).controlSize(.small)
                    } else {
                        Text("已核对").font(.system(size: 8.5)).foregroundStyle(CodexTheme.green)
                    }
                }
            }
            if paper.isReadOnlyPublished {
                Text("已发表并冻结：正文、质量门、投稿与归档记录不可直接修改。")
                    .font(.system(size: 9.5)).foregroundStyle(CodexTheme.green)
                if let publication = paper.publications.last {
                    Text("\(publication.journalName) · \(publication.doi) · \(publication.volume) \(publication.issue) \(publication.pages)")
                        .font(.system(size: 9)).foregroundStyle(CodexTheme.secondary)
                }
                Button("开启发表后修订（创建新 Paper 分支）") { createPostPublicationBranch(paper) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            } else {
                Button("添加 Proof 核对项") { addProofItem(paper) }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("仅保存 DOI / 卷期草稿") { registerPublication(paper, confirmPublished: false) }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("确认已正式发表并冻结") { registerPublication(paper, confirmPublished: true) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                Text("DOI/URL 只做格式校验，不代表已验证注册。确认发表会冻结当前稿件及所选归档版本；之后修订必须创建新 Paper 分支。")
                    .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
            }
        }
        .padding(12)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold))
    }

    private func conceptionEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("N01 / N03 · 猜想、缺口与创新点").font(.system(size: 12, weight: .semibold))
            if let hypothesis = paper.hypotheses.first {
                Text(hypothesis.statement.isEmpty ? "尚未填写研究假说" : hypothesis.statement)
                    .font(.system(size: 10.5))
                Text("状态：\(hypothesis.status) · 版本 \(hypothesis.version) · 人工确认 \(hypothesis.humanConfirmedAt == nil ? "否" : "是")")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
            }
            Button(paper.hypotheses.isEmpty ? "添加研究假说" : "更新研究假说") {
                editHypothesis(paper)
            }
            .buttonStyle(.bordered).controlSize(.small)

            ForEach(paper.gaps) { gap in
                Text("缺口：\(gap.statement)").font(.system(size: 10))
            }
            Button("登记文献缺口") { addGap(paper) }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(12)
    }

    private func designEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("N05 / N06 · 方案与预实验").font(.system(size: 12, weight: .semibold))
            if let plan = paper.studyPlans.last {
                Text(plan.technicalRoute.isEmpty ? "尚未填写技术路线" : plan.technicalRoute)
                    .font(.system(size: 10.5))
                Text("对照：\(plan.controls.isEmpty ? "待补充" : plan.controls)")
                    .font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
            }
            HStack {
                Button(paper.studyPlans.isEmpty ? "填写研究方案" : "更新方案") { editPlan(paper) }
                Button("记录预实验结果") { editPreflight(paper) }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(12)
    }

    private func artifactsCard(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("产物与版本").font(.system(size: 12, weight: .semibold))
            if paper.artifacts.isEmpty {
                Text("暂无版本。从当前节点启动 Mission 或导入文件后，候选产物会出现在这里。")
                    .font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
            }
            ForEach(paper.artifacts.suffix(12).reversed()) { artifact in
                HStack {
                    Text("v\(artifact.version)").font(.system(size: 9, design: .monospaced))
                    Text(artifact.title).font(.system(size: 10))
                    if artifact.isFrozen { Text("冻结").font(.system(size: 8)).foregroundStyle(CodexTheme.blue) }
                    if artifact.needsRecheck { Text("待复核").font(.system(size: 8)).foregroundStyle(CodexTheme.orange) }
                    Spacer()
                    Text(artifact.nodeID).font(.system(size: 8.5, design: .monospaced))
                }
                if artifact.role == .rawData || !artifact.acquisitionMetadata.isEmpty {
                    Text("哈希 \(artifact.sha256.isEmpty ? "未计算" : String(artifact.sha256.prefix(16))) · 父版本 \(artifact.parentVersionIDs.count) · 来源 \(artifact.sourceNodeID.isEmpty ? artifact.nodeID : artifact.sourceNodeID) · \(artifact.acquisitionMetadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "，"))")
                        .font(.system(size: 7.5)).foregroundStyle(CodexTheme.tertiary).lineLimit(2)
                }
            }
        }
        .padding(12)
    }

    private func submissionsCard(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("投稿与审稿").font(.system(size: 12, weight: .semibold))
                Spacer()
                if selectedStage == .submission {
                    Button("导入审稿意见") { showingReviewImport = true }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
            if paper.submissions.isEmpty {
                Text("尚未登记投稿。生成投稿包不等于已投稿。")
                    .font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
            }
            supplementRequestsCard(paper)
            ForEach(paper.submissions) { submission in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(submission.journalName) · \(submission.status.title)")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(submission.userConfirmedSubmission ? "已由你确认投稿" : "待投稿/仅准备材料")
                        .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    ForEach(submission.rounds) { round in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("第 \(round.number) 轮 · \(round.comments.count) 条意见 · \(round.responses.filter(\.isClosed).count) 条关闭")
                                .font(.system(size: 9.5, weight: .medium))
                            ForEach(round.comments) { comment in
                                let response = round.responses.first { $0.commentID == comment.id }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(comment.originalText).font(.system(size: 9)).lineLimit(3)
                                    Text(response.map { "回复：\($0.responseFinal.isEmpty ? $0.responseDraft : $0.responseFinal)" } ?? "尚未创建回复")
                                        .font(.system(size: 8.5)).foregroundStyle(CodexTheme.secondary).lineLimit(3)
                                    Text(response?.sectionLocators.isEmpty == false ? "定位：\(response!.sectionLocators.joined(separator: "、"))" : "缺少修改/证据定位")
                                        .font(.system(size: 8)).foregroundStyle(response?.sectionLocators.isEmpty == false ? CodexTheme.tertiary : CodexTheme.orange)
                                    HStack(spacing: 8) {
                                        Button(response == nil ? "起草回复" : "编辑回复/定位") {
                                            editResponse(comment, round: round, submission: submission, paper: paper)
                                        }
                                        if let response, !response.isClosed {
                                            Button("作者确认并关闭") {
                                                confirmResponse(response, round: round, submission: submission, paper: paper)
                                            }
                                        } else if response?.isClosed == true {
                                            Text("已闭环").font(.system(size: 8)).foregroundStyle(CodexTheme.green)
                                        }
                                    }
                                    .buttonStyle(.bordered).controlSize(.small)
                                }
                                .padding(7)
                                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
                            }
                            Button("关闭本轮并准备 G5 证据") { closeReviewRound(round, submission: submission, paper: paper) }
                                .buttonStyle(.bordered).controlSize(.small)
                                .disabled(paper.isReadOnlyPublished)
                            if round.decision == "closed" {
                                Text("材料已齐备；请到当前阶段的 G5 卡片执行唯一的人工整门批准。")
                                    .font(.system(size: 8)).foregroundStyle(CodexTheme.orange)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
    }

    private func supplementRequestsCard(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("补实验/补计算").font(.system(size: 10, weight: .semibold))
                Spacer()
                Button("从内审/审稿问题创建") { createSupplementRequest(paper) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(paper.isReadOnlyPublished)
            }
            ForEach(paper.supplementRequests) { request in
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.reason).font(.system(size: 9.5))
                    Text("\(request.targetNodeIDs.isEmpty ? request.targetNodeID : request.targetNodeIDs.joined(separator: "/")) · \(request.status) · 结果 \(request.resultArtifactIDs.count) 项")
                        .font(.system(size: 8)).foregroundStyle(CodexTheme.secondary)
                    HStack(spacing: 7) {
                        if let missionID = request.missionID {
                            Text("Mission \(missionID.uuidString.prefix(8))；完成并同步产物后可回填，不会自动关闭意见。")
                                .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary)
                        } else {
                            Button("从此请求启动 Mission") { startSupplementMission(request, paper: paper) }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                            Button("关联已有 Mission") { attachSupplementMission(request, paper: paper) }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    if request.status == "resultsReady" {
                        Button("登记结果并使下游待复核") { recordSupplementResults(request, paper: paper) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                .padding(6)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private func createSupplementRequest(_ paper: ResearchPaper) {
        let comments = paper.submissions.flatMap { submission in
            submission.rounds.flatMap { round in
                round.comments.map { "review:\($0.id.uuidString) · \($0.originalText.prefix(30))" }
            }
        }
        let issues = paper.reviewIssues.map { "issue:\($0.id.uuidString) · \($0.title)" }
        let choices = (issues + comments).prefix(12).joined(separator: "\n")
        promptText(title: "创建补实验请求", message: "填写原因、目标 N08–N11 和关联问题。可选关联：\(choices)", initial: "原因：\n目标节点（逗号分隔）：N08\n内审/评论 ID（逗号，可空）：\n现有数据 Artifact ID（逗号，可空）：") { text in
            let reason = Self.fieldValue("原因：", in: text, until: "目标节点（逗号分隔）：")
            let nodes = Self.fieldValue("目标节点（逗号分隔）：", in: text, until: "内审/评论 ID（逗号，可空）：")
                .components(separatedBy: CharacterSet(charactersIn: "，, ")).filter { !$0.isEmpty }
            let idTokens = Self.fieldValue("内审/评论 ID（逗号，可空）：", in: text, until: "现有数据 Artifact ID（逗号，可空）：")
                .components(separatedBy: CharacterSet(charactersIn: "，, \n"))
            let ids = idTokens.compactMap(UUID.init(uuidString:))
            let data = Self.fieldValue("现有数据 Artifact ID（逗号，可空）：", in: text, until: nil)
                .components(separatedBy: CharacterSet(charactersIn: "，, \n")).compactMap(UUID.init(uuidString:))
            let issueIDs = Set(paper.reviewIssues.map(\.id))
            let commentIDs = Set(paper.submissions.flatMap(\.rounds).flatMap { $0.comments.map(\.id) })
            var updated = paper
            do {
                _ = try PaperExperimentEngine.createSupplementRequest(
                    reason: reason,
                    linkedIssueIDs: ids.filter { issueIDs.contains($0) },
                    linkedReviewCommentIDs: ids.filter { commentIDs.contains($0) },
                    targetNodeIDs: nodes, existingDataArtifactIDs: data, paper: &updated
                )
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func startSupplementMission(_ request: SupplementExperimentRequest, paper: ResearchPaper) {
        pendingSupplementRequestID = request.id
        let nodeID = request.targetNodeIDs.first ?? request.targetNodeID
        onStartMission?(nodeID)
    }

    private func attachSupplementMission(_ request: SupplementExperimentRequest, paper: ResearchPaper) {
        promptText(title: "关联 Mission", message: "粘贴已创建的 Mission UUID。可先从 N08–N11 启动任务，再回到这里关联。", initial: "") { text in
            guard let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            var updated = paper
            do {
                try PaperExperimentEngine.attachMission(requestID: request.id, missionID: id, paper: &updated)
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func recordSupplementResults(_ request: SupplementExperimentRequest, paper: ResearchPaper) {
        promptText(title: "回填补实验结果", message: "填写真实结果摘要和已同步的结果 Artifact ID。回填只使下游与检查失效，不会关闭作者意见。", initial: "结果摘要：\n结果 Artifact ID（逗号分隔）：") { text in
            let summary = Self.fieldValue("结果摘要：", in: text, until: "结果 Artifact ID（逗号分隔）：")
            let ids = Self.fieldValue("结果 Artifact ID（逗号分隔）：", in: text, until: nil)
                .components(separatedBy: CharacterSet(charactersIn: "，, \n")).compactMap(UUID.init(uuidString:))
            var updated = paper
            do {
                _ = try PaperExperimentEngine.recordReadyResults(
                    requestID: request.id, resultSummary: summary,
                    resultArtifactIDs: ids, paper: &updated
                )
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func submissionEditor(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("N22–N27 · 外部事实需人工登记").font(.system(size: 11, weight: .semibold))
            Button("登记待投稿包") { registerSubmission(paper) }
                .buttonStyle(.bordered).controlSize(.small)
            if let submission = paper.submissions.first(where: { !$0.userConfirmedSubmission }) {
                Button("我已在期刊系统完成投稿") { confirmSubmitted(submission, paper: paper) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
            if let submission = paper.submissions.first(where: { $0.userConfirmedSubmission }) {
                Button("登记编辑决定（人工核对原文）") { registerDecision(submission, paper: paper) }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("新建审稿轮次") { addReviewRound(submission, paper: paper) }
                    .buttonStyle(.bordered).controlSize(.small)
                if submission.decisions.contains(where: { $0.kind == SubmissionStatus.rejected.rawValue }) {
                    Button("创建转投分支") { transferPaper(submission, paper: paper) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .padding(12)
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(CodexTheme.tertiary)
            Text(value).font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
        }
    }

    private func titleBinding(_ paper: ResearchPaper) -> Binding<String> {
        Binding(get: { paper.title }, set: { value in
            var updated = paper
            updated.title = value
            updated.workingTitle = value
            store.upsert(updated)
        })
    }

    private func approve(_ gate: PaperGateRecord) {
        guard var paper else { return }
        switch gate.gateID {
        case .g4: PaperCompletionEngine.prepareG4Checks(paper: &paper)
        case .g6: PaperCompletionEngine.prepareG6Checks(paper: &paper)
        default: PaperStructuredEvidenceEngine.prepare(paper: &paper)
        }
        do {
            try PaperLifecycleEngine.approve(gate: gate.gateID, comment: gateComment, paper: &paper)
            if let next = try PaperLifecycleEngine.advanceAfterApproval(gate: gate.gateID, paper: &paper) {
                selectedStage = next
            }
            store.upsert(paper)
            gateComment = ""
        } catch { store.lastError = error.localizedDescription }
    }

    private func decideCheck(_ check: GateCheck, gate: PaperGateRecord, result: GateAutomaticResult, reason: String) {
        guard var paper else { return }
        do {
            try PaperLifecycleEngine.decideCheck(
                checkID: check.id, gate: gate.gateID, decision: result, reason: reason, paper: &paper
            )
            store.upsert(paper)
        } catch { store.lastError = error.localizedDescription }
    }

    private func changeRelevance(_ node: PaperNodeDefinition, relevance: PaperNodeRelevance = .included, paper: ResearchPaper) {
        let title = relevance == .notApplicable ? "将 \(node.id) 标为不适用" : "恢复 \(node.id)"
        let message = relevance == .notApplicable
            ? "必须说明该节点为何不适用于本研究；其出口检查会记录来源并转为 N/A。optional 不会自动免除检查。"
            : "恢复后相关检查会重新待核验，旧人工批准不会保留。可填写新的说明。"
        promptText(title: title, message: message, initial: paper.stageRecord(selectedStage)?.nodeProgress[node.id]?.relevanceReason ?? "") { text in
            guard var updated = self.paper else { return }
            do {
                try PaperLifecycleEngine.setRelevance(nodeID: node.id, relevance: relevance, reason: text, paper: &updated)
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func requestChanges(_ gate: PaperGateRecord) {
        guard var paper else { return }
        do {
            try PaperLifecycleEngine.requestChanges(gate: gate.gateID, comment: gateComment, paper: &paper)
            store.upsert(paper)
            gateComment = ""
        } catch { store.lastError = error.localizedDescription }
    }

    private func reopenForPivot(_ paper: ResearchPaper) {
        var updated = paper
        let ids = Set(updated.artifacts.filter { ["N03", "N05", "N06"].contains($0.nodeID) }.map(\.id))
        do {
            try PaperArtifactIndex.reopen(stage: .design, reason: gateComment.isEmpty ? "预结果不支持，需要修改方案或假说" : gateComment, sourceArtifactIDs: ids, paper: &updated)
            store.upsert(updated)
        } catch { store.lastError = error.localizedDescription }
    }

    private func editHypothesis(_ paper: ResearchPaper) {
        let alert = NSAlert()
        alert.messageText = "研究假说"
        alert.informativeText = "写下可检验的假说。AI 不能替你确认其科学价值。"
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 90))
        field.string = paper.hypotheses.first?.statement ?? paper.workingTitle
        field.font = .systemFont(ofSize: 12)
        alert.accessoryView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 110)).also { scroll in
            scroll.documentView = field
            scroll.hasVerticalScroller = true
        }
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var updated = paper
        var hypothesis = updated.hypotheses.first ?? ResearchHypothesis()
        hypothesis.statement = field.string
        hypothesis.version += updated.hypotheses.isEmpty ? 0 : 1
        hypothesis.humanConfirmedAt = Date()
        if updated.hypotheses.isEmpty { updated.hypotheses.append(hypothesis) } else { updated.hypotheses[0] = hypothesis }
        store.upsert(updated)
    }

    private func addGap(_ paper: ResearchPaper) {
        promptText(title: "登记研究缺口", message: "写明缺口及证据来源；无来源时会保持待核验。", initial: "") { text in
            var updated = paper
            updated.gaps.append(ResearchGapItem(statement: text))
            store.upsert(updated)
        }
    }

    private func editPlan(_ paper: ResearchPaper) {
        promptText(title: "研究方案", message: "技术路线、对照、重复、统计和安全要求可分段填写。", initial: paper.studyPlans.last?.technicalRoute ?? "") { text in
            var updated = paper
            var plan = updated.studyPlans.last ?? StudyPlanRecord()
            if !plan.technicalRoute.isEmpty { plan.version += 1 }
            plan.technicalRoute = text
            if updated.studyPlans.isEmpty { updated.studyPlans.append(plan) } else { updated.studyPlans[updated.studyPlans.count - 1] = plan }
            store.upsert(updated)
        }
    }

    private func editPreflight(_ paper: ResearchPaper) {
        promptText(title: "预实验/预计算结果", message: "记录真实趋势、瓶颈与干扰。是否支持假说由你判断。", initial: paper.preflightRecords.last?.resultSummary ?? "") { text in
            var updated = paper
            var record = updated.preflightRecords.last ?? PreflightRecord()
            record.resultSummary = text
            record.recordedAt = Date()
            if updated.preflightRecords.isEmpty { updated.preflightRecords.append(record) } else { updated.preflightRecords[updated.preflightRecords.count - 1] = record }
            store.upsert(updated)
        }
    }

    // MARK: Structured record actions

    private func commit(_ paper: ResearchPaper, action: String, title: String) {
        var updated = paper
        updated.auditEvents.append(PaperAuditEvent(kind: action, title: title))
        store.upsert(updated)
    }

    private func addExclusion(_ paper: ResearchPaper) {
        promptText(title: "登记异常/排除", message: "目标、原始位置和理由均必填。保存后只是提议，需再次明确批准才改变有效数据集。", initial: "目标（样本/行/字段）：\n原始位置（文件/行号）：\n理由：\n替代/变换：\n来源 Artifact ID（多个用逗号，可空）：") { text in
            let target = Self.fieldValue("目标（样本/行/字段）：", in: text, until: "原始位置（文件/行号）：")
            let locator = Self.fieldValue("原始位置（文件/行号）：", in: text, until: "理由：")
            let reason = Self.fieldValue("理由：", in: text, until: "替代/变换：")
            let replacement = Self.fieldValue("替代/变换：", in: text, until: "来源 Artifact ID（多个用逗号，可空）：")
            let idsText = Self.fieldValue("来源 Artifact ID（多个用逗号，可空）：", in: text, until: nil)
            let ids = idsText.components(separatedBy: CharacterSet(charactersIn: "，, \n")).compactMap(UUID.init(uuidString:))
            var updated = paper
            do {
                _ = try PaperExperimentEngine.proposeExclusion(
                    target: target, originalLocator: locator, reason: reason,
                    replacement: replacement, sourceArtifactIDs: ids, paper: &updated
                )
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func approveExclusion(_ item: DataExclusionRecord, paper: ResearchPaper) {
        promptText(title: "批准数据排除/变换", message: "批准后，相关统计、图表、Claim 和当前章节会自动标记待复核；原始版本不会被删除。请写下你核对原始记录后的理由。", initial: item.reason) { text in
            var updated = paper
            do {
                _ = try PaperExperimentEngine.approveExclusion(exclusionID: item.id, reason: text, paper: &updated)
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func registerRawData(_ paper: ResearchPaper) {
        let panel = NSOpenPanel()
        panel.title = "选择原始数据或实验记录文件"
        panel.message = "将登记文件哈希、来源与采集元数据；原件不会被覆盖。可先选择文件，再补充采集信息。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            promptText(title: "采集与实验元数据", message: "来源节点、仪器/代码版本、参数和操作者应可追溯；同一原件的新版本请使用新文件名。", initial: "标题：\(url.lastPathComponent)\n来源/设备/代码版本：\n参数：\n操作者：\n实验记录：\n父数据版本 ID（可空）：") { text in
                let title = Self.fieldValue("标题：", in: text, until: "来源/设备/代码版本：")
                let source = Self.fieldValue("来源/设备/代码版本：", in: text, until: "参数：")
                let parameters = Self.fieldValue("参数：", in: text, until: "操作者：")
                let operatorName = Self.fieldValue("操作者：", in: text, until: "实验记录：")
                let record = Self.fieldValue("实验记录：", in: text, until: "父数据版本 ID（可空）：")
                let parent = UUID(uuidString: Self.fieldValue("父数据版本 ID（可空）：", in: text, until: nil))
                let registration = RawDataRegistration(
                    title: title.isEmpty ? url.lastPathComponent : title,
                    relativePath: "data/\(url.lastPathComponent)",
                    sourceNodeID: "N08",
                    metadata: ["source": source, "parameters": parameters, "operator": operatorName],
                    experimentRecord: record,
                    parentArtifactID: parent
                )
                var updated = paper
                do {
                    _ = try PaperExperimentEngine.registerRawData(fileURL: url, registration: registration, paper: &updated)
                    store.upsert(updated)
                } catch { store.lastError = error.localizedDescription }
            }
        }
    }

    private func addStatisticalResult(_ paper: ResearchPaper) {
        promptText(title: "登记统计结果", message: "包含 endpoint、方法、效应量/CI、样本数、多重比较和代码/结果位置。", initial: "问题/终点：\n方法：\n效应量与 CI：\n样本数：\n不确定性：\n多重比较：\n复现位置：") { text in
            var updated = paper
            let result = StatisticalResultRecord(questionOrEndpoint: text)
            updated.statisticalResults.append(result)
            store.upsert(updated)
        }
    }

    private func addFigureCheck(_ paper: ResearchPaper) {
        promptText(title: "登记图表核查", message: "写明图号、样本数、误差定义、单位/坐标轴和统计显著性。", initial: "图/表：\nn：\n误差定义：\n单位与坐标轴：\n统计方法与显著性：\n数据/代码位置：") { text in
            var updated = paper
            updated.figureChecks.append(FigureCheckItem(title: text))
            store.upsert(updated)
        }
    }

    private func approveFigure(_ check: FigureCheckItem, paper: ResearchPaper) {
        guard !check.sampleSize.isEmpty, !check.errorDefinition.isEmpty, !check.unitsAndAxes.isEmpty else {
            store.lastError = "样本数、误差定义、单位/坐标轴未填写完整，不能核查通过"
            return
        }
        var updated = paper
        guard let index = updated.figureChecks.firstIndex(where: { $0.id == check.id }) else { return }
        updated.figureChecks[index].humanApproved = true
        commit(updated, action: "figure_human_checked", title: "人工核查图表：\(check.title.prefix(40))")
    }

    private func editStoryline(_ paper: ResearchPaper) {
        promptText(title: "Storyline", message: "按“问题→局限→思路→证据→机制→意义/局限”写下主线。", initial: paper.storylines.last.map {
            [$0.problem, $0.gap, $0.approach, $0.evidence, $0.mechanism, $0.significanceAndLimits].joined(separator: "\n")
        } ?? "") { text in
            var updated = paper
            var storyline = updated.storylines.last ?? StorylineRecord()
            storyline.problem = text
            storyline.confirmedByHuman = false
            storyline.updatedAt = Date()
            if let index = updated.storylines.lastIndex(where: { $0.id == storyline.id }) {
                updated.storylines[index] = storyline
            } else { updated.storylines.append(storyline) }
            store.upsert(updated)
        }
    }

    private func createManuscriptRevision(_ paper: ResearchPaper) {
        guard var updated = self.paper else { return }
        do {
            let revision = try PaperManuscriptEngine.createRevision(
                paper: &updated, changeSummary: "新建候选稿件版本"
            )
            store.upsert(updated)
            if let section = revision.sections.first { selectSection(section, revision: revision) }
        } catch { store.lastError = error.localizedDescription }
    }

    private func addBibliography(_ paper: ResearchPaper) {
        promptText(title: "登记文献", message: "citationKey、标题、DOI/sourceID。只有你在可靠来源核对后才能标记 metadataVerified。", initial: "citationKey：\n标题：\nDOI：\nsourceID：") { text in
            let lines = text.components(separatedBy: .newlines)
            func value(_ key: String) -> String {
                lines.first { $0.hasPrefix(key) }?.dropFirst(key.count).trimmingCharacters(in: .whitespaces) ?? ""
            }
            let key = value("citationKey：")
            guard !key.isEmpty else { store.lastError = "citationKey 不能为空"; return }
            var updated = paper
            var entry = BibliographyEntry(citationKey: key, title: value("标题："))
            entry.doi = value("DOI：")
            entry.sourceID = value("sourceID：")
            updated.bibliography.append(entry)
            store.upsert(updated)
        }
    }

    private func addClaim(_ paper: ResearchPaper) {
        promptText(title: "登记核心主张", message: "分别写下结论、适用范围和证据边界。候选主张不会自动标记为已验证。", initial: "主张：\n适用范围：\n证据边界：") { text in
            let statement = Self.fieldValue("主张：", in: text, until: "适用范围：")
            guard !statement.isEmpty else {
                store.lastError = "核心主张不能为空。"
                return
            }
            var updated = paper
            var claim = Claim(text: statement)
            let scope = Self.fieldValue("适用范围：", in: text, until: "证据边界：")
            let boundary = Self.fieldValue("证据边界：", in: text, until: nil)
            claim.scope = [scope, boundary.isEmpty ? "" : "证据边界：\(boundary)"]
                .filter { !$0.isEmpty }.joined(separator: "\n")
            updated.claims.append(claim)
            selectedClaimID = claim.id
            store.upsert(updated)
        }
    }

    private func linkClaim(_ claim: Claim, paper: ResearchPaper) {
        promptText(title: "关联证据与稿件位置", message: "证据 sourceID（DOI/Artifact ID/图号）、定位、立场；章节 ID 可在稿件数据中复制。只有人工核对后才勾选核验。", initial: "来源 ID：\n定位：\n立场：support\n章节 ID（多个用逗号）：\n人工核验：否") { text in
            var updated = paper
            guard let index = updated.claims.firstIndex(where: { $0.id == claim.id }) else { return }
            let draft = ClaimFormParser.evidence(text)
            guard !draft.sourceID.isEmpty else {
                store.lastError = "关联证据必须填写真实来源 ID；不会创建空来源。"
                return
            }
            var link = EvidenceLink(sourceID: draft.sourceID, sourceType: .other)
            link.locator = draft.locator
            link.stance = draft.stance
            link.verifiedByHuman = draft.verifiedByHuman
            updated.claims[index].evidenceLinks.append(link)
            if draft.invalidSectionTokens > 0 {
                store.lastError = "部分章节 ID 无效；证据已保留，但未保存无效的章节定位。请复制完整 UUID 后重试。"
            }
            updated.claims[index].sectionIDs = draft.sectionIDs
            store.upsert(updated)
        }
    }

    private func markClaimChecked(_ claim: Claim, paper: ResearchPaper) {
        promptText(title: "复核 Claim 与下游表述", message: "请记录你核对新数据、图表、证据边界和相关章节后的结论。", initial: "") { reason in
            var updated = paper
            do {
                try PaperManuscriptEngine.markClaimRechecked(claimID: claim.id, reason: reason, paper: &updated)
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func addJournalProfile(_ paper: ResearchPaper) {
        promptText(title: "期刊官方来源", message: "指标可留空或填 unknown。必须提供官方投稿指南/期刊页面 URL 与查询时间；不会把传闻影响因子当成事实。", initial: "期刊：\n官方来源 URL：\n影响因子：unknown\n接收率：unknown\n审稿周期：unknown") { text in
            var profile = JournalProfile()
            profile.name = Self.fieldValue("期刊：", in: text, until: "官方来源 URL：")
            profile.impactFactor = Self.fieldValue("影响因子：", in: text, until: "接收率：")
            profile.acceptanceRate = Self.fieldValue("接收率：", in: text, until: "审稿周期：")
            profile.reviewTime = Self.fieldValue("审稿周期：", in: text, until: nil)
            let source = Self.fieldValue("官方来源 URL：", in: text, until: "影响因子：")
            var updated = paper
            do {
                _ = try PaperCompletionEngine.registerJournalProfile(profile, sourceURL: source, paper: &updated)
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func chooseSubmissionFiles(_ submission: SubmissionRecord, paper: ResearchPaper) {
        let panel = NSOpenPanel()
        panel.title = "选择要冻结的投稿文件"
        panel.message = "请选择稿件 PDF/TeX、图表、补充材料等真实文件；将复制到论文 submission 目录并生成 SHA-256 清单。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            let urls = panel.urls
            var accessing: [URL] = []
            for url in urls where url.startAccessingSecurityScopedResource() {
                accessing.append(url)
            }
            defer { accessing.forEach { $0.stopAccessingSecurityScopedResource() } }
            do {
                let result = try PaperCompletionEngine.buildSubmissionPackage(
                    paper: paper, paperStore: store, submissionID: submission.id,
                    fileURLs: urls, journalName: submission.journalName.isEmpty ? "待填期刊" : submission.journalName
                )
                store.upsert(result.paper)
                NSWorkspace.shared.open(result.directory)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func transferPaper(_ submission: SubmissionRecord, paper: ResearchPaper) {
        promptText(title: "创建转投分支", message: "输入新期刊与转投原因。原论文的投稿、决定和审稿历史会保留；新 Paper 从内审阶段重新确认 G4，不继承外部投稿状态。", initial: "新期刊：\n原因：") { text in
            let journal = Self.fieldValue("新期刊：", in: text, until: "原因：")
            let reason = Self.fieldValue("原因：", in: text, until: nil)
            let branch = PaperCompletionEngine.makeTransfer(from: paper, newJournalName: journal, reason: reason)
            store.upsert(branch)
            store.select(id: branch.id)
            selectedStage = .internalReview
        }
    }

    private func addInternalReviewIssue(_ paper: ResearchPaper) {
        promptText(title: "内审问题", message: "记录问题、位置、严重度和建议；关闭时必须填写处理结果。", initial: "问题：\n位置：\n严重度：major\n建议：") { text in
            var updated = paper
            updated.reviewIssues.append(InternalReviewIssue(title: text, detail: ""))
            store.upsert(updated)
        }
    }

    private func resolveReviewIssue(_ issue: InternalReviewIssue, paper: ResearchPaper) {
        promptText(title: "处理内审问题", message: "说明已完成的修改、证据，或延期/不采纳理由。", initial: issue.resolution) { text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                store.lastError = "关闭或延期内审问题必须填写理由"
                return
            }
            var updated = paper
            guard let index = updated.reviewIssues.firstIndex(where: { $0.id == issue.id }) else { return }
            updated.reviewIssues[index].status = "closed"
            updated.reviewIssues[index].resolution = text
            commit(updated, action: "internal_review_closed", title: "关闭内审问题：\(issue.title.prefix(40))")
        }
    }

    private func addAuthor(_ paper: ResearchPaper) {
        promptText(title: "作者与 CRediT", message: "姓名、单位、顺序和角色（如 conceptualization, methodology, writing）。确认必须由作者本人或你明确登记，不得代签。", initial: "姓名：\n单位：\n顺序：\nCRediT：\n利益冲突：") { text in
            let lines = text.components(separatedBy: .newlines)
            func value(_ key: String) -> String {
                lines.first { $0.hasPrefix(key) }?.dropFirst(key.count).trimmingCharacters(in: .whitespaces) ?? ""
            }
            let name = value("姓名：")
            guard !name.isEmpty else { store.lastError = "作者姓名不能为空"; return }
            var updated = paper
            var author = AuthorRecord(name: name, order: Int(value("顺序：")) ?? updated.authors.count)
            author.affiliation = value("单位：")
            author.creditRoles = value("CRediT：").components(separatedBy: [",", "，", "/"]).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            author.conflictOfInterest = value("利益冲突：")
            updated.authors.append(author)
            store.upsert(updated)
        }
    }

    private func confirmAuthor(_ author: AuthorRecord, paper: ResearchPaper) {
        promptText(title: "登记作者确认", message: "仅在作者本人已确认，或你明确获得授权时登记。将同时确认贡献、利益冲突和对当前稿件版本的投稿同意。", initial: "确认来源（例如：作者邮件/本人现场确认）：") { text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                store.lastError = "必须记录确认来源"
                return
            }
            var updated = paper
            guard let index = updated.authors.firstIndex(where: { $0.id == author.id }) else { return }
            updated.authors[index].contributionConfirmed = true
            updated.authors[index].conflictConfirmed = true
            updated.authors[index].submissionConsent = true
            updated.authors[index].confirmedAt = Date()
            updated.authors[index].confirmationSource = text
            commit(updated, action: "author_confirmation_recorded", title: "登记作者确认：\(author.name)")
        }
    }

    private func addCompliance(_ paper: ResearchPaper) {
        promptText(title: "合规/伦理/数据声明", message: "类型（ethics/dataAvailability/consent）、声明和审批编号；如不适用，请明确填写 N/A 理由。", initial: "类型：ethics\n声明：\n审批/来源：\n不适用理由（如适用）：") { text in
            var updated = paper
            let kind = text.components(separatedBy: .newlines).first { $0.hasPrefix("类型：") }.map { String($0.dropFirst(3)) } ?? "ethics"
            var record = ComplianceRecord(kind: kind)
            record.statement = text
            updated.complianceRecords.append(record)
            store.upsert(updated)
        }
    }

    private func confirmCompliance(_ record: ComplianceRecord, paper: ResearchPaper) {
        promptText(title: "确认合规声明", message: "填写真实声明/审批来源；若不适用，请给出合法理由。", initial: record.notApplicableReason) { text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            var updated = paper
            guard let index = updated.complianceRecords.firstIndex(where: { $0.id == record.id }) else { return }
            if text.localizedCaseInsensitiveContains("不适用") || text.localizedCaseInsensitiveContains("N/A") {
                updated.complianceRecords[index].notApplicableReason = text
                updated.complianceRecords[index].humanConfirmed = false
            } else {
                updated.complianceRecords[index].statement = text
                updated.complianceRecords[index].humanConfirmed = true
            }
            commit(updated, action: "compliance_confirmed", title: "人工确认合规项：\(record.kind)")
        }
    }

    private func editArchive(_ paper: ResearchPaper) {
        promptText(title: "数据与代码归档", message: "仓库/DOI/访问条件、数据可用性声明、预注册链接。不得伪造公开 DOI。", initial: paper.archives.last.map {
            "数据：\($0.dataRepositoryURL)\n代码：\($0.codeRepositoryURL)\nDOI：\($0.archiveDOI)\n访问：\($0.accessInstructions)\n声明：\($0.dataAvailabilityStatement)\n预注册：\($0.preregistrationURL)"
        } ?? "") { text in
            var updated = paper
            var archive = updated.archives.last ?? ArchiveRecord()
            archive.dataAvailabilityStatement = text
            archive.humanConfirmed = true
            archive.archivedAt = Date()
            if let index = updated.archives.lastIndex(where: { $0.id == archive.id }) {
                updated.archives[index] = archive
            } else { updated.archives.append(archive) }
            commit(updated, action: "archive_recorded", title: "登记数据/代码归档")
        }
    }

    private func addProofItem(_ paper: ResearchPaper) {
        promptText(title: "Proof 核对项", message: "记录作者/单位/基金/公式/图表/参考文献等具体差异。", initial: "核对项与位置：\n差异：") { text in
            var updated = paper
            updated.proofItems.append(ProofCheckItem(title: text))
            store.upsert(updated)
        }
    }

    private func resolveProof(_ item: ProofCheckItem, paper: ResearchPaper) {
        promptText(title: "处理 Proof 差异", message: "记录接受、修改或询问期刊的结果；所有差异处理完且经人工确认后 G6 才可通过。", initial: item.resolution) { text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                store.lastError = "必须记录处理结果"
                return
            }
            var updated = paper
            guard let index = updated.proofItems.firstIndex(where: { $0.id == item.id }) else { return }
            updated.proofItems[index].resolution = text
            updated.proofItems[index].status = "resolved"
            updated.proofItems[index].resolvedAt = Date()
            commit(updated, action: "proof_item_resolved", title: "Proof 项已处理：\(item.title.prefix(40))")
        }
    }

    private func registerPublication(_ paper: ResearchPaper, confirmPublished: Bool) {
        let artifactChoices = paper.artifacts.suffix(10).map { "\($0.id.uuidString) · \($0.title) v\($0.version)" }.joined(separator: "\n")
        promptText(
            title: confirmPublished ? "确认正式发表并冻结论文" : "保存发表元数据草稿",
            message: confirmPublished
                ? "这是不可在原 Paper 撤销的终态操作。请确认期刊已正式发表，并填写至少一项卷/期/页码/文章号及一个归档 Artifact ID。\(artifactChoices)"
                : "仅保存可靠来源的 DOI/卷期信息，不改变论文状态。DOI 格式校验不等于注册验证。",
            initial: "DOI：\n期刊：\n卷：\n期：\n页码：\n文章号：\n正式 URL：\n归档 Artifact ID（多个用逗号）："
        ) { text in
            let rawDOI = Self.fieldValue("DOI：", in: text, until: "期刊：")
            let journal = Self.fieldValue("期刊：", in: text, until: "卷：")
            let volume = Self.fieldValue("卷：", in: text, until: "期：")
            let issue = Self.fieldValue("期：", in: text, until: "页码：")
            let pages = Self.fieldValue("页码：", in: text, until: "文章号：")
            let article = Self.fieldValue("文章号：", in: text, until: "正式 URL：")
            let url = Self.fieldValue("正式 URL：", in: text, until: "归档 Artifact ID（多个用逗号）：")
            let ids = Self.fieldValue("归档 Artifact ID（多个用逗号）：", in: text, until: nil)
                .components(separatedBy: CharacterSet(charactersIn: "，, \n")).compactMap(UUID.init(uuidString:))
            var updated = paper
            do {
                if confirmPublished {
                    let registration = PaperLifecycleEngine.PublicationRegistration(
                        doi: rawDOI, url: url, journalName: journal, volume: volume,
                        issue: issue, pages: pages, articleNumber: article,
                        confirmedByUser: true, archivedArtifactIDs: ids
                    )
                    _ = try PaperLifecycleEngine.registerPublished(registration, paper: &updated)
                } else {
                    let doi = rawDOI.isEmpty ? "" : try PaperCompletionEngine.normalizeAndValidateDOI(rawDOI)
                    var publication = PublicationRecord(title: updated.title, doi: doi)
                    publication.journalName = journal
                    publication.volume = volume
                    publication.issue = issue
                    publication.pages = [pages, article].filter { !$0.isEmpty }.joined(separator: " / ")
                    publication.url = url
                    publication.confirmedByUser = false
                    if let index = updated.publications.firstIndex(where: { !doi.isEmpty && $0.doi.lowercased() == doi.lowercased() }) {
                        publication.id = updated.publications[index].id
                        updated.publications[index] = publication
                    } else {
                        updated.publications.append(publication)
                    }
                    updated.auditEvents.append(PaperAuditEvent(kind: "publication_metadata_registered", title: "保存发表元数据草稿", detail: doi))
                }
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func createPostPublicationBranch(_ paper: ResearchPaper) {
        promptText(title: "开启发表后修订", message: "原 Paper、发表记录和冻结版本不会改变。新分支从稿件副本创建草稿，并重新经过必要质量门。请说明修订原因。", initial: "") { reason in
            do {
                let branch = try PaperLifecycleEngine.makePostPublicationRevision(from: paper, reason: reason)
                store.upsert(branch)
                store.select(id: branch.id)
                selectedStage = .storyline
            } catch { store.lastError = error.localizedDescription }
        }
    }

    // MARK: Review responses and external decisions

    private func editResponse(_ comment: ReviewComment, round: ReviewRound, submission: SubmissionRecord, paper: ResearchPaper) {
        let existing = round.responses.first { $0.commentID == comment.id }
        let initial = """
        回复：
        \(existing?.responseFinal ?? existing?.responseDraft ?? "")

        修改位置（章节/页码/段落）：
        \(existing?.sectionLocators.joined(separator: "；") ?? "")

        证据版本 ID（可选，多个用逗号）：
        \(existing?.evidenceArtifactVersionIDs.map(\.uuidString).joined(separator: "，") ?? "")
        """
        promptText(title: "逐条回复", message: "回复必须真实反映修改；定位可填写章节/段落，证据版本可从产物列表复制。保存草稿不等于作者确认。", initial: initial) { text in
            var updated = paper
            guard let sIndex = updated.submissions.firstIndex(where: { $0.id == submission.id }),
                  let rIndex = updated.submissions[sIndex].rounds.firstIndex(where: { $0.id == round.id }) else { return }
            var response = updated.submissions[sIndex].rounds[rIndex].responses.first { $0.commentID == comment.id }
                ?? ResponseItem(commentID: comment.id)
            response.responseDraft = Self.fieldValue("回复：", in: text, until: "修改位置（章节/页码/段落）：")
            let locator = Self.fieldValue("修改位置（章节/页码/段落）：", in: text, until: "证据版本 ID（可选，多个用逗号）：")
            response.sectionLocators = locator.components(separatedBy: "；").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let evidence = Self.fieldValue("证据版本 ID（可选，多个用逗号）：", in: text, until: nil)
            response.evidenceArtifactVersionIDs = evidence.components(separatedBy: CharacterSet(charactersIn: "，,\n"))
                .compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
            if let index = updated.submissions[sIndex].rounds[rIndex].responses.firstIndex(where: { $0.id == response.id }) {
                updated.submissions[sIndex].rounds[rIndex].responses[index] = response
            } else {
                updated.submissions[sIndex].rounds[rIndex].responses.append(response)
            }
            updated.auditEvents.append(PaperAuditEvent(kind: "review_response_draft_saved", title: "保存审稿回复草稿", detail: String(comment.originalText.prefix(80))))
            store.upsert(updated)
        }
    }

    private func confirmResponse(_ response: ResponseItem, round: ReviewRound, submission: SubmissionRecord, paper: ResearchPaper) {
        var updated = paper
        guard let sIndex = updated.submissions.firstIndex(where: { $0.id == submission.id }),
              let rIndex = updated.submissions[sIndex].rounds.firstIndex(where: { $0.id == round.id }),
              let index = updated.submissions[sIndex].rounds[rIndex].responses.firstIndex(where: { $0.id == response.id }) else { return }
        var item = updated.submissions[sIndex].rounds[rIndex].responses[index]
        guard !item.responseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !item.responseFinal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            store.lastError = "请先填写回复"
            return
        }
        guard !item.sectionLocators.isEmpty || !item.evidenceArtifactVersionIDs.isEmpty else {
            store.lastError = "请填写修改位置或证据版本后再确认"
            return
        }
        if item.responseFinal.isEmpty { item.responseFinal = item.responseDraft }
        item.authorStatus = .confirmed
        item.isClosed = true
        updated.submissions[sIndex].rounds[rIndex].responses[index] = item
        updated.auditEvents.append(PaperAuditEvent(kind: "review_response_confirmed", title: "作者确认并关闭一条审稿回复"))
        store.upsert(updated)
    }

    private func closeReviewRound(_ round: ReviewRound, submission: SubmissionRecord, paper: ResearchPaper) {
        var updated = paper
        do {
            try PaperLifecycleEngine.closeReviewRound(submissionID: submission.id, roundID: round.id, paper: &updated)
            store.upsert(updated)
        } catch { store.lastError = error.localizedDescription }
    }

    private func registerDecision(_ submission: SubmissionRecord, paper: ResearchPaper) {
        promptText(title: "编辑决定", message: "粘贴决定原文并选择类型：revisionRequired / rejected / accepted / peerReview。只有你确认这是真实外部邮件后才保存。", initial: "类型：revisionRequired\n决定原文：\n来源附件/位置：") { text in
            let typeRaw = text.components(separatedBy: .newlines).first { $0.hasPrefix("类型：") }.map { String($0.dropFirst(3)) } ?? "revisionRequired"
            guard let kind = SubmissionStatus(rawValue: typeRaw.trimmingCharacters(in: .whitespaces)), kind.isExternalFact else {
                store.lastError = "无效的外部决定类型"
                return
            }
            var updated = paper
            do {
                try PaperLifecycleEngine.registerEditorialDecision(
                    submissionID: submission.id, kind: kind, detail: text,
                    sourceArtifactID: nil, userConfirmed: true, paper: &updated
                )
                store.upsert(updated)
            } catch { store.lastError = error.localizedDescription }
        }
    }

    private func addReviewRound(_ submission: SubmissionRecord, paper: ResearchPaper) {
        var updated = paper
        guard let index = updated.submissions.firstIndex(where: { $0.id == submission.id }) else { return }
        let next = (updated.submissions[index].rounds.map(\.number).max() ?? 0) + 1
        updated.submissions[index].rounds.append(ReviewRound(number: next))
        store.upsert(updated)
        showingReviewImport = true
    }

    private func registerSubmission(_ paper: ResearchPaper) {
        var updated = paper
        let revision = updated.manuscripts.first?.currentRevisionID ?? UUID()
        PaperLifecycleEngine.registerSubmission(journalName: "待填期刊", revisionID: revision, packageArtifactID: nil, paper: &updated)
        store.upsert(updated)
    }

    private func confirmSubmitted(_ submission: SubmissionRecord, paper: ResearchPaper) {
        var updated = paper
        do {
            try PaperLifecycleEngine.confirmSubmitted(submissionID: submission.id, externalManuscriptID: "", paper: &updated)
            store.upsert(updated)
        } catch { store.lastError = error.localizedDescription }
    }

    private var newPaperSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建 SCI 论文项目").font(.system(size: 17, weight: .semibold))
            TextField("论文工作标题", text: $newTitle)
            Picker("研究类型", selection: $newType) {
                ForEach(PaperResearchType.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                Button("取消") { showingNewPaper = false }
                Button("创建") {
                    if let created = store.create(title: newTitle, researchType: newType) {
                        selectedStage = .conception
                        newTitle = ""
                        showingNewPaper = false
                        onOpenMission?(created.id)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 430)
    }

    private var reviewImportSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导入审稿意见原文").font(.system(size: 16, weight: .semibold))
            Text("请保留审稿人编号与原始内容。这里只建立本地记录，不会自动声称已投稿或已外审。")
                .font(.system(size: 10)).foregroundStyle(CodexTheme.secondary)
            TextEditor(text: $reviewText).frame(height: 220)
            HStack {
                Button("取消") { showingReviewImport = false }
                Button("保存原文并拆分") { importReviews() }
                    .buttonStyle(.borderedProminent)
                    .disabled(reviewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func importReviews() {
        guard var paper, let submissionIndex = paper.submissions.firstIndex(where: { $0.status != .preparing }) else { return }
        let chunks = reviewText.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var round = paper.submissions[submissionIndex].rounds.last ?? ReviewRound(number: 1)
        if paper.submissions[submissionIndex].rounds.last == nil {
            round.comments = chunks.map { ReviewComment(originalText: $0) }
            paper.submissions[submissionIndex].rounds.append(round)
        } else {
            round.comments.append(contentsOf: chunks.map { ReviewComment(originalText: $0) })
            let index = paper.submissions[submissionIndex].rounds.count - 1
            paper.submissions[submissionIndex].rounds[index] = round
        }
        store.upsert(paper)
        reviewText = ""
        showingReviewImport = false
    }

    private static func fieldValue(_ marker: String, in text: String, until endMarker: String?) -> String {
        guard let range = text.range(of: marker) else { return "" }
        var value = String(text[range.upperBound...])
        if let endMarker, let end = value.range(of: endMarker) {
            value = String(value[..<end.lowerBound])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func promptText(title: String, message: String, initial: String, onSave: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
        field.string = initial
        field.font = .systemFont(ofSize: 12)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 120))
        scroll.documentView = field
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onSave(field.string)
    }

    private func checkColor(_ result: GateAutomaticResult) -> Color {
        switch result {
        case .pass: CodexTheme.green
        case .warn: CodexTheme.orange
        case .fail: .red
        case .unavailable, .notApplicable: CodexTheme.tertiary
        }
    }

    private func statusColor(_ status: PaperStageStatus) -> Color {
        switch status {
        case .passed: CodexTheme.green
        case .inProgress: CodexTheme.blue
        case .blocked, .changesRequested: CodexTheme.orange
        case .notStarted: CodexTheme.tertiary
        }
    }
}

private extension GateDecision {
    var title: String {
        switch self {
        case .pending: "待人工决定"
        case .approved: "已批准"
        case .changesRequested: "退回修改"
        case .redirected: "已转向"
        }
    }
}

private extension GateAutomaticResult {
    var title: String {
        switch self {
        case .pass: "通过"
        case .warn: "警告"
        case .fail: "失败"
        case .unavailable: "待核验"
        case .notApplicable: "不适用"
        }
    }
}

private extension PaperNodeRelevance {
    var title: String {
        switch self {
        case .included: "必需"
        case .optional: "可选"
        case .notApplicable: "不适用"
        }
    }
}

private extension PaperNodeProgressStatus {
    var title: String {
        switch self {
        case .notStarted: "未开始"
        case .draftReady: "候选产物"
        case .running: "执行中"
        case .needsChanges: "待修改"
        case .completed: "完成"
        case .notApplicable: "不适用"
        }
    }
}

private extension SubmissionStatus {
    var title: String { rawValue }
}

private extension NSScrollView {
    func also(_ configure: (NSScrollView) -> Void) -> NSScrollView {
        configure(self)
        return self
    }
}

private struct DecisionReasonSheet: View {
    let title: String
    let message: String
    let requireReason: Bool
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    @State private var reason = ""
    @State private var reviewer = "本地用户"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(message).font(.system(size: 10)).foregroundStyle(CodexTheme.secondary)
            TextField("核验人", text: $reviewer).textFieldStyle(.roundedBorder)
            TextEditor(text: $reason)
                .font(.system(size: 11)).frame(height: 110)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            HStack {
                Button("取消", action: onCancel)
                Spacer()
                Button("保存人工结论") { onSave(reason, reviewer) }
                    .buttonStyle(.borderedProminent)
                    .disabled(reviewer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             || (requireReason && reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
