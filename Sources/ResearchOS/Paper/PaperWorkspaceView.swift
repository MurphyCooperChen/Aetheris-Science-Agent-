import SwiftUI

struct PaperWorkspaceView: View {
    @Bindable var store: PaperStore
    @Binding var paperID: UUID
    var onOpenMission: ((UUID) -> Void)?
    var onOpenCanvas: (() -> Void)?
    var onStartMission: ((String) -> Void)?

    @State private var selectedStage: PaperStage = .conception
    @State private var gateComment = ""
    @State private var showingNewPaper = false
    @State private var newTitle = ""
    @State private var newType: PaperResearchType = .experiment
    @State private var showingReviewImport = false
    @State private var reviewText = ""
    @State private var showAllGateChecks = false
    @State private var selectedClaimID: UUID?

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
            }
            TextField("论文工作标题", text: titleBinding(paper))
                .textFieldStyle(.plain)
                .font(.system(size: 23, weight: .semibold))
            HStack(spacing: 10) {
                Text(paper.researchType.title)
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
        let unresolved = gate?.checks.filter { $0.automaticResult == .fail || ($0.automaticResult == .unavailable && !$0.humanVerified && $0.evidenceRefs.isEmpty) }.count ?? 0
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(gate.gateID.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(gate.decision.title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(gate.decision == .approved ? CodexTheme.green : CodexTheme.orange)
            }
            Text("自动检查只提供证据；通过、退回和转向必须由你确认。")
                .font(.system(size: 9.5))
                .foregroundStyle(CodexTheme.secondary)

            ForEach(gate.checks.prefix(showAllGateChecks ? gate.checks.count : 4)) { check in
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(checkColor(check.automaticResult)).frame(width: 6, height: 6).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(check.title).font(.system(size: 10))
                        if !check.detail.isEmpty {
                            Text(check.detail).font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                        }
                    }
                    Spacer()
                    Text(check.automaticResult.title)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(checkColor(check.automaticResult))
                    if check.automaticResult == .unavailable && !check.humanVerified {
                        Button("人工核验") { verify(check, gate: gate) }
                            .buttonStyle(.plain)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.accent)
                    } else if check.humanVerified {
                        Text("已人工核验").font(.system(size: 8)).foregroundStyle(CodexTheme.green)
                    }
                }
            }
            if gate.checks.count > 4 {
                Button(showAllGateChecks ? "收起检查项" : "展开全部 \(gate.checks.count) 项检查") {
                    showAllGateChecks.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 9))
                .foregroundStyle(CodexTheme.accent)
            }

            TextField("人工意见：通过 warn/unknown/不适用项时必须填写理由", text: $gateComment, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 10.5))
                .lineLimit(2...5)
                .padding(9)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }

            HStack(spacing: 8) {
                Button("人工批准") { approve(gate) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityIdentifier("paper.gate.approve.\(gate.gateID.rawValue)")
                Button("退回修改") { requestChanges(gate) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityIdentifier("paper.gate.reject.\(gate.gateID.rawValue)")
                if selectedStage == .design {
                    Button("预结果不支持，改假说/方案") { reopenForPivot(paper) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                if let error = store.lastError {
                    Text(error).font(.system(size: 9)).foregroundStyle(.red).lineLimit(2)
                }
            }
        }
        .padding(13)
        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(CodexTheme.border) }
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
                        Button("让 Agent 执行此节点") { onStartMission?(node.id) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .accessibilityLabel("让 Agent 执行 \(node.id) \(node.title)")
                            .accessibilityIdentifier("paper.node.run.\(node.id)")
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
            Button("登记异常/排除及理由") { addExclusion(paper) }
                .buttonStyle(.bordered).controlSize(.small)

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

            if let manuscript = paper.manuscripts.first,
               let revision = manuscript.revisions.first(where: { $0.id == manuscript.currentRevisionID }) ?? manuscript.revisions.last {
                Text("当前稿件：v\(revision.version) · \(revision.label) · \(revision.sections.count) 节")
                    .font(.system(size: 9.5))
                ForEach(revision.sections.prefix(10)) { section in
                    Text("\(section.heading.isEmpty ? section.kind.rawValue : section.heading) · 引文 \(section.citationKeys.count) · 主张 \(section.claimIDs.count)")
                        .font(.system(size: 8.5)).foregroundStyle(CodexTheme.secondary)
                }
            } else {
                Text("尚未建立正式 Manuscript；普通报告不会自动冒充论文稿件。")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
            }
            Button("新建稿件版本") { createManuscriptRevision(paper) }
                .buttonStyle(.bordered).controlSize(.small)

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
            Button("添加 Proof 核对项") { addProofItem(paper) }
                .buttonStyle(.bordered).controlSize(.small)
            Button("人工登记 DOI / 卷期") { registerPublication(paper) }
                .buttonStyle(.bordered).controlSize(.small)
            Text("DOI 只做格式与来源登记，不代表已在线发表；提交校样和发表状态必须来自你确认的期刊外部事实。")
                .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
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
                            Button("关闭本轮返修") { closeReviewRound(round, submission: submission, paper: paper) }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(12)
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
        default: break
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

    private func verify(_ check: GateCheck, gate: PaperGateRecord) {
        guard var paper else { return }
        do {
            try PaperLifecycleEngine.verifyManually(checkID: check.id, gate: gate.gateID, paper: &paper)
            store.upsert(paper)
        } catch { store.lastError = error.localizedDescription }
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
        promptText(title: "登记异常/排除", message: "写明目标、原始位置、理由和替代处理。保存后仍需你单独批准排除。", initial: "目标：\n原始位置：\n理由：\n替代/变换：") { text in
            var updated = paper
            var item = DataExclusionRecord(target: "待指明数据/样本", reason: text)
            item.originalLocator = ""
            updated.exclusions.append(item)
            store.upsert(updated)
        }
    }

    private func approveExclusion(_ item: DataExclusionRecord, paper: ResearchPaper) {
        guard !item.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            store.lastError = "排除必须填写理由"
            return
        }
        var updated = paper
        guard let index = updated.exclusions.firstIndex(where: { $0.id == item.id }) else { return }
        updated.exclusions[index].approvedByHuman = true
        updated.exclusions[index].approvedAt = Date()
        commit(updated, action: "data_exclusion_approved", title: "人工批准数据排除：\(item.target)")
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
        var updated = paper
        var manuscript = updated.manuscripts.first ?? Manuscript(title: paper.title)
        let previous = manuscript.revisions.last
        var revision = ManuscriptRevision(version: (previous?.version ?? 0) + 1, label: "draft")
        revision.parentRevisionID = previous?.id
        revision.changeSummary = "用户在本地新建候选稿件版本"
        let kinds: [ManuscriptSectionKind] = [.title, .abstract, .introduction, .methods, .results, .discussion, .conclusion, .references]
        revision.sections = kinds.enumerated().map { index, kind in
            var section = ManuscriptSection(kind: kind)
            section.ordinal = index
            return section
        }
        manuscript.revisions.append(revision)
        manuscript.currentRevisionID = revision.id
        if updated.manuscripts.isEmpty { updated.manuscripts.append(manuscript) } else { updated.manuscripts[0] = manuscript }
        commit(updated, action: "manuscript_revision_created", title: "新建稿件 v\(revision.version)")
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
        var updated = paper
        guard let index = updated.claims.firstIndex(where: { $0.id == claim.id }) else { return }
        updated.claims[index].needsRecheck = false
        updated.auditEvents.append(PaperAuditEvent(kind: "claim_rechecked", title: "人工复核主张及下游表述"))
        store.upsert(updated)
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

    private func registerPublication(_ paper: ResearchPaper) {
        promptText(title: "人工登记 DOI / 卷期", message: "仅录入你从期刊或可靠来源确认的信息。DOI 会做格式检查，但不会被视为在线存在证明。", initial: "DOI：\n期刊：\n卷：\n期：\n页码：\n来源 URL：") { text in
            let lines = text.components(separatedBy: .newlines)
            let rawDOI = lines.first { $0.hasPrefix("DOI：") }.map { String($0.dropFirst(4)).trimmingCharacters(in: .whitespaces) } ?? ""
            let doi: String
            do {
                doi = try PaperCompletionEngine.normalizeAndValidateDOI(rawDOI)
            } catch {
                store.lastError = error.localizedDescription
                return
            }
            var updated = paper
            var publication = PublicationRecord(title: updated.title, doi: doi)
            publication.journalName = lines.first { $0.hasPrefix("期刊：") }.map { String($0.dropFirst(3)) } ?? ""
            publication.volume = lines.first { $0.hasPrefix("卷：") }.map { String($0.dropFirst(2)) } ?? ""
            publication.issue = lines.first { $0.hasPrefix("期：") }.map { String($0.dropFirst(2)) } ?? ""
            publication.pages = lines.first { $0.hasPrefix("页码：") }.map { String($0.dropFirst(3)) } ?? ""
            publication.url = lines.first { $0.hasPrefix("来源 URL：") }.map { String($0.dropFirst(7)) } ?? ""
            publication.confirmedByUser = true
            if let index = updated.publications.firstIndex(where: { $0.doi.lowercased() == doi.lowercased() }) {
                publication.id = updated.publications[index].id
                updated.publications[index] = publication
            } else {
                updated.publications.append(publication)
            }
            updated.auditEvents.append(PaperAuditEvent(kind: "publication_metadata_registered", title: "人工登记发表元数据", detail: "DOI \(doi)"))
            store.upsert(updated)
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
                        // 新论文已落盘：立即把当前工作区切到这篇论文，而不是停留在旧论文。
                        paperID = created.id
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
