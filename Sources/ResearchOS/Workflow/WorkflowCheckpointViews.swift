import SwiftUI
import UniformTypeIdentifiers

struct WorkflowCheckpointPanel: View {
    @Environment(WorkspaceStore.self) private var store

    let request: WorkflowCheckpointRequest
    let onResolve: (WorkflowCheckpointDecision) -> Void
    let onDefer: () -> Void

    @State private var instruction: String
    @State private var materials: [WorkflowCheckpointMaterial] = []
    @State private var selectedKind: WorkflowCheckpointMaterialKind
    @State private var selectedPaperID: UUID?
    @State private var selectedDatasetID: UUID?
    @State private var resourceMode: ResourceMode = .paper
    @State private var showingPDFImporter = false
    @State private var showingUpstream = false
    @State private var errorMessage: String?
    @State private var isImporting = false

    enum ResourceMode: String, CaseIterable, Identifiable {
        case paper = "已有论文"
        case dataset = "已有数据集"
        var id: String { rawValue }
    }

    init(
        request: WorkflowCheckpointRequest,
        onResolve: @escaping (WorkflowCheckpointDecision) -> Void,
        onDefer: @escaping () -> Void
    ) {
        self.request = request
        self.onResolve = onResolve
        self.onDefer = onDefer
        _instruction = State(initialValue: "")
        _selectedKind = State(initialValue: request.allowedMaterialKinds.first ?? .paper)
    }

    private var projectID: UUID? {
        request.projectID ?? store.projects.first?.id
    }

    private var papers: [Paper] {
        guard let projectID else { return [] }
        return store.papers.filter { $0.projectID == projectID }
    }

    private var datasets: [ResearchDataset] {
        guard let projectID else { return [] }
        return store.datasets.filter { $0.projectID == projectID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("人工检查点 · \(request.title)", systemImage: "hand.raised.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CodexTheme.orange)
                    Text(request.prompt)
                        .font(.system(size: 10.5))
                        .foregroundStyle(CodexTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Text("运行 \(request.runID.uuidString.prefix(8))")
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
            }

            disclosureUpstream

            VStack(alignment: .leading, spacing: 6) {
                CodexSectionLabel(text: "继续指导")
                TextEditor(text: $instruction)
                    .font(.system(size: 11))
                    .scrollContentBackground(.hidden)
                    .padding(7)
                    .frame(minHeight: 72, maxHeight: 110)
                    .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
                Text("指导会进入检查点的 guidance 输出；不会自动修改上游报告或原始资料。")
                    .font(.system(size: 8.5))
                    .foregroundStyle(CodexTheme.tertiary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CodexSectionLabel(text: "补充资料")
                    Spacer()
                    Picker("资料类型", selection: $selectedKind) {
                        ForEach(request.allowedMaterialKinds) { kind in
                            Label(kind.displayName, systemImage: kind.symbol).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                Picker("资料来源", selection: $resourceMode) {
                    ForEach(ResourceMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 250)

                HStack(spacing: 8) {
                    switch resourceMode {
                    case .paper:
                        Picker("选择论文", selection: $selectedPaperID) {
                            Text("选择当前项目论文").tag(UUID?.none)
                            ForEach(papers) { paper in
                                Text(paper.title).tag(Optional(paper.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        Button("添加") { addSelectedPaper() }
                            .disabled(selectedPaperID == nil)
                    case .dataset:
                        Picker("选择数据集", selection: $selectedDatasetID) {
                            Text("选择当前项目数据集").tag(UUID?.none)
                            ForEach(datasets) { dataset in
                                Text(dataset.name).tag(Optional(dataset.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        Button("添加") { addSelectedDataset() }
                            .disabled(selectedDatasetID == nil)
                    }
                    Button {
                        showingPDFImporter = true
                    } label: {
                        Label(isImporting ? "导入中…" : "导入 PDF", systemImage: "square.and.arrow.down")
                    }
                    .disabled(isImporting || projectID == nil)
                }

                if !materials.isEmpty {
                    ForEach(materials) { material in
                        HStack(spacing: 7) {
                            Image(systemName: material.kind.symbol)
                                .font(.system(size: 9))
                                .foregroundStyle(CodexTheme.secondary)
                            Text(material.kind.displayName)
                                .font(.system(size: 8.5))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 4))
                            Text(material.title)
                                .font(.system(size: 9.5))
                                .lineLimit(1)
                            Spacer()
                            Button {
                                materials.removeAll { $0.id == material.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(CodexTheme.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("移除这项资料")
                        }
                    }
                } else {
                    Text("可只填写指导继续；资料不是必需项。新导入的 PDF 会复制到当前项目的 Papers 目录。")
                        .font(.system(size: 8.5))
                        .foregroundStyle(CodexTheme.tertiary)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.orange)
            }

            Divider().overlay(CodexTheme.border)
            HStack(spacing: 9) {
                Button("稍后处理", action: onDefer)
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.secondary)
                Spacer()
                Button("停止此检查点", role: .destructive) {
                    resolve(stopped: true)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundStyle(Color.red)
                CodexButton(title: "提交并继续", systemImage: "play.fill", style: .primary, compact: true) {
                    resolve(stopped: false)
                }
            }
            Text("停止只会跳过此检查点的下游分支；其他并行分支和已完成节点的产物会保留。")
                .font(.system(size: 8.5))
                .foregroundStyle(CodexTheme.tertiary)
        }
        .padding(18)
        .frame(width: 570)
        .background(CodexTheme.background)
        .fileImporter(
            isPresented: $showingPDFImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: true
        ) { result in
            importPDFs(result)
        }
        .onAppear {
            selectedPaperID = papers.first?.id
            selectedDatasetID = datasets.first?.id
        }
    }

    private var disclosureUpstream: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showingUpstream.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7))
                        .rotationEffect(.degrees(showingUpstream ? 90 : 0))
                    Text("查看上游摘要与影响范围")
                        .font(.system(size: 9.5, weight: .medium))
                    Spacer()
                    Text("提交前不会调度下游")
                        .font(.system(size: 8.5))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                .foregroundStyle(CodexTheme.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showingUpstream {
                Text(request.upstreamSummary.isEmpty ? "没有已连接的上游值。" : request.upstreamSummary)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.secondary)
                    .textSelection(.enabled)
                    .lineLimit(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func addSelectedPaper() {
        guard let paperID = selectedPaperID,
              let paper = papers.first(where: { $0.id == paperID }) else { return }
        guard !materials.contains(where: { $0.paperID == paperID }) else { return }
        materials.append(WorkflowCheckpointMaterial(
            kind: selectedKind,
            title: paper.title,
            paperID: paperID,
            relativePath: paper.fileName,
            locator: "paper:\(paperID.uuidString)"
        ))
    }

    private func addSelectedDataset() {
        guard let datasetID = selectedDatasetID,
              let dataset = datasets.first(where: { $0.id == datasetID }) else { return }
        guard !materials.contains(where: { $0.datasetID == datasetID }) else { return }
        materials.append(WorkflowCheckpointMaterial(
            kind: selectedKind,
            title: dataset.name,
            datasetID: datasetID,
            relativePath: dataset.fileName,
            locator: "dataset:\(datasetID.uuidString)"
        ))
    }

    private func importPDFs(_ result: Result<[URL], Error>) {
        guard let projectID else {
            errorMessage = "请先为工作流选择研究项目，再导入 PDF。"
            return
        }
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            isImporting = true
            errorMessage = nil
            var imported = 0
            for url in urls {
                do {
                    let paper = try store.importPaper(from: url, projectID: projectID)
                    if !materials.contains(where: { $0.paperID == paper.id }) {
                        materials.append(WorkflowCheckpointMaterial(
                            kind: selectedKind,
                            title: paper.title,
                            paperID: paper.id,
                            relativePath: paper.fileName,
                            locator: "paper:\(paper.id.uuidString)"
                        ))
                    }
                    imported += 1
                } catch {
                    errorMessage = "部分 PDF 未导入：\(error.localizedDescription)"
                }
            }
            isImporting = false
            if imported > 0 { selectedPaperID = papers.first?.id }
        }
    }

    private func resolve(stopped: Bool) {
        errorMessage = nil
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stopped && trimmed.isEmpty && materials.isEmpty {
            // An explicit empty confirmation is valid, but make the user's
            // intent unambiguous when no guidance or material was supplied.
            instruction = "确认继续"
        }
        let decision = WorkflowCheckpointDecision(
            runID: request.runID,
            nodeID: request.nodeID,
            attemptID: request.attemptID,
            instruction: stopped ? "" : instruction,
            materials: stopped ? [] : materials,
            stopped: stopped
        )
        onResolve(decision)
    }
}
