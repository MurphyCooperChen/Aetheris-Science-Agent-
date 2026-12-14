import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct WorkflowCanvasView: View {
    @Environment(WorkspaceStore.self) private var workspaceStore
    @State private var canvas: WorkflowCanvasViewModel
    @State private var showingNodeLibrary = false
    @State private var panStartOffset: CGSize?
    @State private var backgroundDragMode: CanvasBackgroundDragMode?
    @State private var marquee: CGRect?
    @State private var selectedTab: WorkflowInspectorTab = .settings
    @State private var isInspectorCollapsed = false
    @State private var inspectorHeight: CGFloat = 232
    @State private var inspectorResizeStart: CGFloat?
    @State private var isSpacePressed = false
    @State private var showingAnnotationPrompt = false
    @State private var annotationText = "研究备注"
    @State private var lastConnectionLocation: CGPoint?
    @State private var magnificationStartScale: Double?
    @State private var viewportSize: CGSize = .zero
    @State private var didApplyInitialViewport = false
    @State private var quickAdd: QuickAddRequest?
    @State private var hoveredEdgeID: UUID?
    @State private var connectionDragStart: CGPoint?
    @State private var showingRunPanel = false
    @State private var presentedCheckpoint: WorkflowCheckpointRequest?
    @State private var nodeContextPacket: AgentContextPacket?
    @State private var runPanelIssues: [WorkflowValidationIssue] = []
    @State private var runPanelModelSummary = ""
    @State private var isDropTargeted = false
    @State private var nodeSearchText = ""
    @State private var isSearchVisible = false
    @State private var searchMatchIndex = 0
    @FocusState private var searchFieldFocused: Bool
    @Environment(\.labCrewReduceMotion) private var reduceMotion
    @FocusState private var canvasFocused: Bool

    /// All ways the quick-add node menu can open, each with its own anchor
    /// and follow-up action once a node type is picked.
    enum QuickAddRequest {
        /// Right-click on blank canvas: drop the node at the clicked point.
        case point(CGPoint)
        /// "+" on an existing connection line: splice the node into that edge.
        case edge(UUID, anchor: CGPoint)
        /// Drag from an output port into empty space: drop node then connect.
        case connection(sourceNodeID: UUID, sourcePortID: String, point: CGPoint)

        var anchor: CGPoint {
            switch self {
            case .point(let point): point
            case .edge(_, let anchor): anchor
            case .connection(_, _, let point): point
            }
        }
    }

    private enum CanvasBackgroundDragMode {
        case pan
        case marquee
    }

    let workflow: ResearchWorkflow
    let store: WorkflowStore
    let execution: WorkflowExecutionViewModel?
    let onWorkflowChange: (ResearchWorkflow) -> Void
    let onRun: () -> Void
    let onRetry: () -> Void
    var onReferenceToChat: ((CanvasContextReference) -> Void)?

    init(
        workflow: ResearchWorkflow,
        store: WorkflowStore,
        execution: WorkflowExecutionViewModel?,
        initialSelectedNodeID: UUID? = nil,
        onWorkflowChange: @escaping (ResearchWorkflow) -> Void,
        onRun: @escaping () -> Void,
        onRetry: @escaping () -> Void = {},
        onReferenceToChat: ((CanvasContextReference) -> Void)? = nil
    ) {
        self.workflow = workflow
        self.store = store
        let canvasModel = WorkflowCanvasViewModel(workflow: workflow, store: store)
        if let initialSelectedNodeID {
            canvasModel.selectedNodeIDs = [initialSelectedNodeID]
        }
        _canvas = State(initialValue: canvasModel)
        self.execution = execution
        self.onWorkflowChange = onWorkflowChange
        self.onRun = onRun
        self.onRetry = onRetry
        self.onReferenceToChat = onReferenceToChat
    }

    var body: some View {
        VStack(spacing: 0) {
            canvasToolbar
            Divider().overlay(CodexTheme.border)
            VStack(spacing: 0) {
                canvasArea
                WorkflowNodeTray(definitions: paletteDefinitions) { definition in
                    addFromTray(definition)
                }
                bottomInspector
            }
        }
        .background(WorkflowCanvasColors.background)
        .sheet(isPresented: $showingNodeLibrary) {
            WorkflowNodeLibraryView { definition in
                let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
                canvas.addNode(kind: definition.kind, atScreenPoint: center, viewport: canvas.currentViewport)
                showingNodeLibrary = false
            }
        }
        .sheet(item: $presentedCheckpoint) { request in
            WorkflowCheckpointPanel(
                request: request,
                onResolve: { decision in
                    execution?.resolveCheckpoint(nodeID: request.nodeID, decision: decision)
                    presentedCheckpoint = nil
                },
                onDefer: { presentedCheckpoint = nil }
            )
            .environment(workspaceStore)
        }
        .sheet(item: $nodeContextPacket) { packet in
            AgentContextPacketView(packet: packet)
        }
        .sheet(isPresented: $showingRunPanel) {
            WorkflowRunPanelView(
                workflow: canvas.workflow,
                issues: runPanelIssues,
                modelSummary: runPanelModelSummary,
                onApplyEdits: applyRunPanelEdits,
                onRun: onRun
            )
        }
        .onChange(of: workflow) { _, newValue in
            guard newValue != canvas.workflow else { return }
            canvas.workflow = newValue
        }
        .onChange(of: execution?.pendingCheckpoint?.id) { _, _ in
            guard presentedCheckpoint == nil else { return }
            presentedCheckpoint = execution?.pendingCheckpoint
        }
        .onReceive(NotificationCenter.default.publisher(for: .labCrewFocusWorkflowNode)) { notification in
            guard let workflowID = notification.userInfo?["workflowID"] as? UUID,
                  workflowID == workflow.id,
                  let nodeID = notification.userInfo?["nodeID"] as? UUID else { return }
            canvas.selectedNodeIDs = [nodeID]
            canvas.focusNode(nodeID, in: viewportSize)
        }
        .onChange(of: canvas.workflow) { _, newValue in
            // Node movement is continuous local UI state. Publish the final
            // value from onEndDrag instead of copying the whole graph to the
            // parent on every pointer movement.
            guard !canvas.isDraggingNodes else { return }
            onWorkflowChange(newValue)
        }
    }

    private func exportWorkflow() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(canvas.workflow.name).json"
        panel.message = "导出工作流定义（不包含 API Key 和完整数据文件）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? canvas.exportWorkflow(to: url)
    }

    /// Resolves a file reference from the current run: execution artifacts
    /// live under the support directory, report files live in the run folder.
    private func resolveRunFile(_ ref: WorkflowFileRef) -> URL? {
        if ref.relativePath.contains("/") {
            return execution?.executionArtifactURL(relativePath: ref.relativePath)
        }
        guard let runID = execution?.run?.id,
              let directory = try? store.runDirectory(for: runID) else { return nil }
        let url = directory.appendingPathComponent(ref.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Appends a node's report to the workflow's project notes (user-
    /// initiated, so no agent approval round-trip is required).
    private func saveReportToNotes(title: String, content: String) -> String {
        guard let projectID = workflow.projectID else {
            return "工作流未关联研究项目，无法写入笔记。"
        }
        guard let index = workspaceStore.projects.firstIndex(where: { $0.id == projectID }) else {
            return "研究项目已不存在，未写入。"
        }
        let previousNotes = workspaceStore.projects[index].notes
        let previousUpdatedAt = workspaceStore.projects[index].updatedAt
        workspaceStore.projects[index].notes += "\n\n## \(title)\n\n\(content)\n"
        workspaceStore.projects[index].updatedAt = Date()
        do {
            try workspaceStore.saveOrThrow()
            return "已保存到项目笔记《\(workspaceStore.projects[index].name)》。"
        } catch {
            workspaceStore.projects[index].notes = previousNotes
            workspaceStore.projects[index].updatedAt = previousUpdatedAt
            return "保存失败：\(error.localizedDescription)"
        }
    }

    /// Exports the latest run's deliverables into one chosen folder: the
    /// primary report as Markdown + PDF + HTML, a retrosynthesis roadmap PDF
    /// when the report contains an arrow chain, and every attached artifact.
    private func exportBundle() {
        guard let run = execution?.run else {
            ResearchExport.presentError("当前工作流还没有运行记录，先运行一次再导出。")
            return
        }
        guard let destination = ResearchExport.chooseDirectory(
            message: "选择资料包导出位置（报告 PDF/HTML、路线图与附件）"
        ) else { return }

        let fileManager = FileManager.default
        var written: [String] = []
        var failures: [String] = []

        // Primary markdown: prefer report_output nodes, fall back to any markdown output.
        var primary: (title: String, content: String)?
        for state in run.nodeStates {
            guard let node = canvas.workflow.node(state.nodeID) else { continue }
            for (_, value) in state.outputs {
                guard case .markdown(let text) = value.payload,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if node.kind == "report_output" || primary == nil {
                    primary = (node.title, text)
                }
            }
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = sanitizedFileName("\(canvas.workflow.name)-\(formatter.string(from: Date()))")

        if let primary {
            let title = primary.title
            func write(_ data: Data, suffix: String, ext: String) {
                let name = sanitizedFileName("\(baseName)-\(suffix).\(ext)")
                do {
                    try data.write(to: destination.appendingPathComponent(name), options: .atomic)
                    written.append(name)
                } catch {
                    failures.append("\(name): \(error.localizedDescription)")
                }
            }
            write(Data(primary.content.utf8), suffix: "报告", ext: "md")
            do {
                write(try MarkdownPDFRenderer.render(markdown: primary.content, title: title), suffix: "报告", ext: "pdf")
            } catch {
                failures.append("报告 PDF: \(error.localizedDescription)")
            }
            write(Data(MarkdownHTMLRenderer.render(markdown: primary.content, title: title).utf8), suffix: "报告", ext: "html")
            if let roadmap = RoadmapParser.parse(markdown: primary.content) {
                do {
                    write(try RoadmapPDFRenderer.render(roadmap, title: title), suffix: "路线图", ext: "pdf")
                } catch {
                    failures.append("路线图 PDF: \(error.localizedDescription)")
                }
            }
        }

        // Attachments (JSON, PNG, Markdown extras…) from every node output.
        for state in run.nodeStates {
            guard let node = canvas.workflow.node(state.nodeID) else { continue }
            for (_, value) in state.outputs {
                guard case .fileRefs(let files) = value.payload else { continue }
                for file in files {
                    guard let url = resolveRunFile(file) else {
                        failures.append("\(file.fileName): 文件已不可用")
                        continue
                    }
                    var name = sanitizedFileName(file.fileName)
                    if fileManager.fileExists(atPath: destination.appendingPathComponent(name).path) {
                        name = sanitizedFileName("\(node.title)-\(file.fileName)")
                    }
                    do {
                        if fileManager.fileExists(atPath: destination.appendingPathComponent(name).path) {
                            try fileManager.removeItem(at: destination.appendingPathComponent(name))
                        }
                        try fileManager.copyItem(at: url, to: destination.appendingPathComponent(name))
                        written.append(name)
                    } catch {
                        failures.append("\(name): \(error.localizedDescription)")
                    }
                }
            }
        }

        if written.isEmpty {
            ResearchExport.presentError(failures.isEmpty ? "没有可导出的产物。" : failures.joined(separator: "\n"))
            return
        }
        var message = "已导出 \(written.count) 个文件到：\n\(destination.path)"
        if !failures.isEmpty {
            message += "\n\n未导出：\n" + failures.joined(separator: "\n")
        }
        ResearchExport.presentInfo(message)
    }

    private func sanitizedFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = name.unicodeScalars.map { invalid.contains($0) ? "_" : Character($0) }
        let trimmed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? "export" : String(trimmed.prefix(160))
    }

    @ViewBuilder
    private var layoutMenuContents: some View {
        Button("自动布局全部节点") { canvas.autoLayout() }
            .disabled(canvas.workflow.nodes.count < 2)
        Button("自动布局选中节点") { canvas.autoLayout(selectedOnly: true) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Divider()
        Button("左对齐") { canvas.alignSelected(.left) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Button("水平居中对齐") { canvas.alignSelected(.centerX) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Button("右对齐") { canvas.alignSelected(.right) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Button("顶部对齐") { canvas.alignSelected(.top) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Button("垂直居中对齐") { canvas.alignSelected(.centerY) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Button("底部对齐") { canvas.alignSelected(.bottom) }
            .disabled(canvas.selectedNodeIDs.count < 2)
        Divider()
        Button("水平等距") { canvas.distributeSelected(.horizontal) }
            .disabled(canvas.selectedNodeIDs.count < 3)
        Button("垂直等距") { canvas.distributeSelected(.vertical) }
            .disabled(canvas.selectedNodeIDs.count < 3)
    }

    private var layoutMenu: some View {
        Menu {
            layoutMenuContents
        } label: {
            Image(systemName: "square.3.layers.3d")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(CodexTheme.secondary)
                .frame(width: 27, height: 27)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("自动布局、对齐与等距")
        .accessibilityLabel("布局与对齐")
    }

    private var canvasToolbar: some View {
        ViewThatFits(in: .horizontal) {
            canvasToolbar(compact: false)
            canvasToolbar(compact: true)
        }
        .padding(.horizontal, 14)
        .frame(height: 49)
        .background(CodexTheme.inspector)
    }

    private func canvasToolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 7 : 9) {
            Text(canvas.workflow.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CodexTheme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: compact ? 118 : 220, alignment: .leading)
            Text("·")
                .foregroundStyle(CodexTheme.tertiary)
            Text("\(canvas.workflow.nodes.count) 个节点")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.tertiary)
                .fixedSize()

            Spacer(minLength: 4)

            if compact {
                Menu {
                    Button("添加节点") { showingNodeLibrary = true }
                    Button("复制选中节点") { canvas.duplicateSelection() }
                        .disabled(canvas.selectedNodeIDs.isEmpty)
                    Button("删除选中") { canvas.deleteSelection() }
                        .disabled(canvas.selectedNodeIDs.isEmpty && canvas.selectedEdgeID == nil)
                    Button("撤销") { canvas.undo() }
                    Button("重做") { canvas.redo() }
                    Button("添加注释") {
                        canvas.addAnnotation(text: "双击编辑注释", at: CGPoint(x: 80, y: 30))
                    }
                    Button("将选中节点编组") {
                        canvas.addGroup(title: "节点分组", nodeIDs: Array(canvas.selectedNodeIDs))
                    }
                    .disabled(canvas.selectedNodeIDs.isEmpty)
                    Divider()
                    layoutMenuContents
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 28, height: 27)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("画布编辑操作")
            } else {
                HStack(spacing: 2) {
                    toolButton("plus", help: "添加节点") { showingNodeLibrary = true }
                    toolButton("square.on.square", help: "复制选中节点") { canvas.duplicateSelection() }
                        .disabled(canvas.selectedNodeIDs.isEmpty)
                    toolButton("trash", help: "删除选中") { canvas.deleteSelection() }
                        .disabled(canvas.selectedNodeIDs.isEmpty && canvas.selectedEdgeID == nil)
                    toolButton("arrow.uturn.backward", help: "撤销") { canvas.undo() }
                    toolButton("arrow.uturn.forward", help: "重做") { canvas.redo() }
                    toolButton("note.text", help: "添加注释") {
                        canvas.addAnnotation(text: "双击编辑注释", at: CGPoint(x: 80, y: 30))
                    }
                    toolButton("rectangle.3.group", help: "将选中节点编组") {
                        canvas.addGroup(title: "节点分组", nodeIDs: Array(canvas.selectedNodeIDs))
                    }
                    .disabled(canvas.selectedNodeIDs.isEmpty)
                    layoutMenu
                    toolButton("magnifyingglass", help: "搜索节点（⌘F）") {
                        isSearchVisible = true
                        searchFieldFocused = true
                    }
                    toolButton("scope", help: "聚焦选中节点") {
                        if let id = canvas.selectedNodeIDs.first {
                            canvas.focusNode(id, in: viewportSize)
                        }
                    }
                    .disabled(canvas.selectedNodeIDs.isEmpty)
                }
                .padding(3)
                .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
            }

            if compact {
                CodexIconButton(systemImage: "square.and.arrow.up", help: "导出工作流", size: 26) {
                    exportWorkflow()
                }
                CodexIconButton(systemImage: "square.stack", help: "导出资料包（报告 PDF/HTML、路线图与附件）", size: 26) {
                    exportBundle()
                }
                CodexIconButton(systemImage: "arrow.up.left.and.arrow.down.right", help: "适应画布", size: 26) {
                    canvas.fitToContent(in: viewportSize)
                }
            } else {
                CodexButton(title: "导出", systemImage: "square.and.arrow.up", compact: true) {
                    exportWorkflow()
                }
                CodexButton(title: "资料包", systemImage: "square.stack", compact: true) {
                    exportBundle()
                }
                CodexButton(title: "适应画布", systemImage: "arrow.up.left.and.arrow.down.right", compact: true) {
                    canvas.fitToContent(in: viewportSize)
                }
            }
            if execution?.isRunning == true {
                CodexButton(title: "停止", systemImage: "stop.fill", compact: true) {
                    execution?.cancel()
                }
            } else {
                if execution?.run?.status == .failed || execution?.run?.status == .cancelled {
                    CodexButton(title: "重跑失败节点", systemImage: "arrow.clockwise", compact: true, action: onRetry)
                }
                CodexButton(title: "运行", systemImage: "play.fill", style: .primary, compact: true, action: openRunPanel)
            }
        }
        .lineLimit(1)
    }

    private func toolButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(CodexTheme.secondary)
                .frame(width: 26, height: 25)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Node search

    private var searchMatches: [WorkflowNode] {
        let query = nodeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return canvas.workflow.nodes.filter { node in
            node.title.localizedCaseInsensitiveContains(query)
            || node.kind.localizedCaseInsensitiveContains(query)
            || (canvas.definition(for: node)?.title.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    @ViewBuilder
    private func nodeSearchOverlay(size: CGSize) -> some View {
        if isSearchVisible {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.tertiary)
                TextField("搜索节点", text: $nodeSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .frame(width: 150)
                    .focused($searchFieldFocused)
                    .onSubmit { jumpToNextMatch(size: size) }
                    .onChange(of: nodeSearchText) { _, _ in
                        searchMatchIndex = 0
                        if let first = searchMatches.first {
                            focusMatch(first, size: size)
                        }
                    }
                if !searchMatches.isEmpty {
                    Text("\(min(searchMatchIndex + 1, searchMatches.count))/\(searchMatches.count)")
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(CodexTheme.tertiary)
                    Button { jumpToPreviousMatch(size: size) } label: {
                        Image(systemName: "chevron.up").frame(width: 18, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("上一个匹配")
                    Button { jumpToNextMatch(size: size) } label: {
                        Image(systemName: "chevron.down").frame(width: 18, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("下一个匹配")
                } else if !nodeSearchText.isEmpty {
                    Text("无结果")
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                Button { closeSearch() } label: {
                    Image(systemName: "xmark").frame(width: 18, height: 20)
                }
                .buttonStyle(.plain)
                .help("关闭搜索")
            }
            .foregroundStyle(CodexTheme.secondary)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(CodexTheme.strongBorder) }
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .onAppear { searchFieldFocused = true }
        }
    }

    private func jumpToNextMatch(size: CGSize) {
        let matches = searchMatches
        guard !matches.isEmpty else { return }
        searchMatchIndex = (searchMatchIndex + 1) % matches.count
        focusMatch(matches[searchMatchIndex], size: size)
    }

    private func jumpToPreviousMatch(size: CGSize) {
        let matches = searchMatches
        guard !matches.isEmpty else { return }
        searchMatchIndex = (searchMatchIndex - 1 + matches.count) % matches.count
        focusMatch(matches[searchMatchIndex], size: size)
    }

    private func focusMatch(_ node: WorkflowNode, size: CGSize) {
        canvas.select(nodeID: node.id)
        canvas.focusNode(node.id, in: size)
    }

    private func closeSearch() {
        isSearchVisible = false
        nodeSearchText = ""
        searchFieldFocused = false
    }

    private var canvasArea: some View {
        GeometryReader { proxy in
            let cullRect = WorkflowCanvasGeometry.viewportRect(
                size: proxy.size,
                scale: canvas.scale,
                offset: canvas.offset
            )
            let visibleNodeIDs = canvasVisibleNodeIDs(in: cullRect)
            let visibleEdgeIDs = canvasVisibleEdgeIDs(
                visibleNodeIDs: visibleNodeIDs,
                cullRect: cullRect
            )
            ZStack(alignment: .bottomLeading) {
                WorkflowDotGrid()
                Color.clear
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        TapGesture().onEnded { canvas.select(nodeID: nil) }
                    )
                    .gesture(backgroundDragGesture)

                CanvasRightClickCapture { point in
                    quickAdd = .point(point)
                }

                ZStack(alignment: .topLeading) {
                    ForEach(canvas.workflow.groups) { group in
                        groupView(group)
                    }
                    ForEach(canvas.workflow.annotations) { annotation in
                        annotationView(annotation)
                    }
                    edgesLayer(visibleEdgeIDs: visibleEdgeIDs)
                    ForEach(displayNodes.filter { visibleNodeIDs.contains($0.id) }) { node in
                        nodeView(node)
                            .offset(
                                x: CGFloat(node.x) * canvas.scale + canvas.offset.width,
                                y: CGFloat(node.y) * canvas.scale + canvas.offset.height
                            )
                    }
                    if canvas.connecting != nil {
                        // While a connection is being made, capture taps above
                        // every card so ports of overlapped nodes stay reachable
                        // through geometric hit testing instead of view order.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(coordinateSpace: .named("canvas")) { location in
                                handleConnectionTap(at: location)
                            }
                    }
                    if let marquee {
                        Path { path in path.addRect(marquee) }
                            .fill(CodexTheme.hover)
                        Path { path in path.addRect(marquee) }
                            .stroke(CodexTheme.secondary.opacity(0.65), lineWidth: 1)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .clipped()
                .coordinateSpace(name: "canvas")

                nodeSearchOverlay(size: proxy.size)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                miniMap
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

                HStack(spacing: 10) {
                    Button("−") { canvas.zoomButton(factor: 0.9, anchor: centerAnchor) }
                        .buttonStyle(.plain)
                    Text("\(Int(canvas.scale * 100))%")
                        .frame(width: 38)
                    Button("＋") { canvas.zoomButton(factor: 1.1, anchor: centerAnchor) }
                        .buttonStyle(.plain)
                    Divider().frame(height: 11)
                    Button("1:1") { canvas.zoomButton(factor: 1 / canvas.scale, anchor: centerAnchor) }
                        .buttonStyle(.plain)
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(CodexTheme.secondary)
                .padding(.horizontal, 10)
                .frame(height: 29)
                .background(CodexTheme.raised.opacity(0.96), in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
                .padding(14)

                VStack(alignment: .leading, spacing: 6) {
                    if let issue = canvas.lastIssue {
                        Text(issue.message)
                    }
                    ForEach(Array((execution?.validationIssues ?? []).prefix(3))) { issue in
                        Button {
                            if let nodeID = issue.nodeID {
                                canvas.select(nodeID: nodeID)
                                canvas.fitToContent(in: proxy.size)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                Text(issue.message).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.orange)
                .padding(9)
                .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 7))
                .padding(.bottom, 52)
                .padding(.horizontal, 14)
                .frame(maxWidth: 430, alignment: .leading)
                .allowsHitTesting(canvas.lastIssue != nil || !(execution?.validationIssues ?? []).isEmpty)

            WorkflowScrollWheelCapture { translation in
                canvas.pan(by: translation)
                canvas.scheduleViewportFinish()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(CodexTheme.secondary.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.text], isTargeted: $isDropTargeted) { providers, location in
                handleNodeDrop(providers: providers, location: location)
            }
            .popover(
                isPresented: Binding(
                    get: { quickAdd != nil },
                    set: { presented in if !presented { quickAdd = nil } }
                ),
                attachmentAnchor: .rect(.rect(CGRect(origin: quickAdd?.anchor ?? .zero, size: CGSize(width: 1, height: 1)))),
                arrowEdge: nil
            ) {
                WorkflowNodeQuickAddMenu(definitions: canvas.nodeDefinitions) { definition in
                    handleQuickAdd(definition)
                }
            }
            .gesture(magnificationGesture)
            .onContinuousHover { phase in
                // When the pointer leaves the canvas window, SwiftUI may not
                // deliver the per-edge onHover exit; clear the stale highlight
                // so a "+" splice button never stays stranded.
                if case .ended = phase { hoveredEdgeID = nil }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($canvasFocused)
            .accessibilityLabel("工作流画布")
            .accessibilityHint("使用方向键移动选中节点，Delete 删除，按住空格拖动以平移画布；右键空白处添加节点。")
            .onKeyPress(keys: [.space], phases: [.down, .up]) { press in
                isSpacePressed = press.phase == .down || press.phase == .repeat
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                guard !canvas.selectedNodeIDs.isEmpty else { return .ignored }
                let step: CGFloat = press.modifiers.contains(.shift) ? 12 : 2
                var translation = CGSize.zero
                switch press.key {
                case .upArrow: translation.height = -step
                case .downArrow: translation.height = step
                case .leftArrow: translation.width = -step
                case .rightArrow: translation.width = step
                default: return .ignored
                }
                canvas.nudgeSelected(byScreenTranslation: translation, checkpointBeforeMove: press.phase == .down)
                return .handled
            }
            .onKeyPress(.delete) {
                canvas.deleteSelection()
                return .handled
            }
            .onKeyPress(.deleteForward) {
                canvas.deleteSelection()
                return .handled
            }
            .onKeyPress(keys: ["z"]) { press in
                guard press.modifiers.contains(.command), press.phase == .down else { return .ignored }
                if press.modifiers.contains(.shift) { canvas.redo() } else { canvas.undo() }
                return .handled
            }
            .onKeyPress(keys: ["f"]) { press in
                guard press.modifiers.contains(.command), press.phase == .down else { return .ignored }
                isSearchVisible = true
                searchFieldFocused = true
                return .handled
            }
            .onKeyPress(.escape) {
                if isSearchVisible {
                    closeSearch()
                    return .handled
                }
                return .ignored
            }
            .onAppear { canvasFocused = true }
            .onChange(of: proxy.size) { _, size in
                viewportSize = size
                guard size.width > 0, size.height > 0 else { return }
                if !didApplyInitialViewport {
                    applyInitialViewport(size: size)
                }
            }
            .onAppear {
                viewportSize = proxy.size
                applyInitialViewport(size: proxy.size)
            }
        }
    }

    private func applyInitialViewport(size: CGSize) {
        guard !didApplyInitialViewport, size.width > 0, size.height > 0 else { return }
        didApplyInitialViewport = true
        let wasOverlapped = WorkflowCanvasGeometry.needsAutomaticArrangement(canvas.workflow.nodes)
        let hasLegacyMissionStack = canvas.workflow.nodes.contains { $0.missionTaskID != nil }
            && canvas.workflow.edges.isEmpty
        if wasOverlapped || hasLegacyMissionStack {
            canvas.autoLayout()
        }
        // A workflow created by MissionPlanner starts at the generic .initial
        // viewport (40,30,0.85), which is not a user-selected camera. Fit it
        // on first display; manual viewports from older edits are preserved
        // unless the graph had to be rearranged.
        let isGenericInitialViewport = canvas.workflow.viewport == .initial
        if canvas.offset == .zero || wasOverlapped || hasLegacyMissionStack || isGenericInitialViewport {
            canvas.fitToContent(in: size)
        }
    }

    private func canvasVisibleNodeIDs(in cullRect: CGRect) -> Set<UUID> {
        var ids = WorkflowCanvasGeometry.renderNodeIDs(canvas.workflow.nodes, in: cullRect)
        if canvas.isDraggingNodes {
            ids.formUnion(canvas.selectedNodeIDs)
        }
        if let sourceNodeID = canvas.connecting?.sourceNodeID {
            ids.insert(sourceNodeID)
        }
        return ids
    }

    private func canvasVisibleEdgeIDs(visibleNodeIDs: Set<UUID>, cullRect: CGRect) -> Set<UUID> {
        guard canvas.workflow.nodes.count > WorkflowCanvasGeometry.fullRenderNodeThreshold else {
            return Set(canvas.workflow.edges.map(\.id))
        }
        return WorkflowCanvasGeometry.visibleEdgeIDs(
            canvas.workflow.edges,
            nodes: canvas.workflow.nodes,
            visibleNodeIDs: visibleNodeIDs,
            viewport: cullRect
        )
    }

    private var centerAnchor: CGSize {
        CGSize(width: viewportSize.width / 2, height: viewportSize.height / 2)
    }

    private var paletteDefinitions: [WorkflowNodeDefinition] {
        WorkflowNodePaletteLayout.commonKinds.compactMap { kind in
            canvas.nodeDefinitions.first { $0.kind == kind && $0.isAvailable }
        }
    }

    private func addFromTray(_ definition: WorkflowNodeDefinition) {
        let size = viewportSize
        let screenPoint = CGPoint(x: size.width / 2, y: size.height / 2)
        canvas.addNode(kind: definition.kind, atScreenPoint: screenPoint, viewport: canvas.currentViewport)
        canvasFocused = true
    }

    private func handleQuickAdd(_ definition: WorkflowNodeDefinition) {
        guard let request = quickAdd else { return }
        quickAdd = nil
        switch request {
        case .point(let point):
            canvas.addNode(kind: definition.kind, atScreenPoint: point, viewport: canvas.currentViewport)
        case .edge(let edgeID, _):
            canvas.insertNode(kind: definition.kind, onEdge: edgeID)
        case .connection(let sourceNodeID, let sourcePortID, let point):
            guard let nodeID = canvas.addNode(kind: definition.kind, atScreenPoint: point, viewport: canvas.currentViewport),
                  let newNode = canvas.workflow.node(nodeID),
                  let source = canvas.workflow.node(sourceNodeID),
                  let output = source.outputs.first(where: { $0.id == sourcePortID }),
                  let input = newNode.inputs.first(where: { $0.kind.accepts(output.kind) })
            else { break }
            canvas.connect(
                sourceNodeID: sourceNodeID,
                sourcePortID: sourcePortID,
                targetNodeID: nodeID,
                targetPortID: input.id
            )
        }
        canvasFocused = true
    }

    private func openRunPanel() {
        guard execution?.isRunning != true else { return }
        runPanelIssues = execution?.validate(canvas.workflow) ?? []
        runPanelModelSummary = modelSummary()
        showingRunPanel = true
    }

    private func modelSummary() -> String {
        guard let execution, !execution.modelProfiles.isEmpty else { return "" }
        let agentNodes = canvas.workflow.nodes.filter { $0.kind == "agent_analysis" }
        guard !agentNodes.isEmpty else { return "" }
        let names = agentNodes.map { node -> String in
            let profileID = node.parameters["model_profile_id"].flatMap { value -> String? in
                if case .string(let id) = value { return id }
                return nil
            }
            guard let profileID,
                  let profile = execution.modelProfiles.first(where: { $0.id.uuidString == profileID })
            else { return "\(node.title)：跟随全局选择" }
            return "\(node.title)：\(profile.name)"
        }
        return "模型配置 — " + names.joined(separator: "；")
    }

    private func applyRunPanelEdits(_ edits: [UUID: [String: WorkflowParameterValue]]) {
        guard !edits.isEmpty else { return }
        canvas.checkpoint()
        for (nodeID, params) in edits {
            guard let index = canvas.workflow.nodes.firstIndex(where: { $0.id == nodeID }) else { continue }
            for (key, value) in params {
                canvas.workflow.nodes[index].parameters[key] = value
            }
        }
        onWorkflowChange(canvas.workflow)
    }

    private func handleNodeDrop(providers: [NSItemProvider], location: CGPoint) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.text.identifier) }) else {
            return false
        }
        let dropViewport = canvas.currentViewport
        provider.loadItem(forTypeIdentifier: UTType.text.identifier, options: nil) { item, _ in
            let kind: String?
            if let data = item as? Data {
                kind = String(data: data, encoding: .utf8)
            } else if let string = item as? String {
                kind = string
            } else if let attributed = item as? NSAttributedString {
                kind = attributed.string
            } else {
                kind = nil
            }
            guard let kind else { return }
            Task { @MainActor in
                guard canvas.nodeDefinitions.contains(where: { $0.kind == kind && $0.isAvailable }) else { return }
                canvas.addNode(kind: kind, atScreenPoint: location, viewport: dropViewport)
                canvasFocused = true
            }
        }
        return true
    }

    private var miniMap: some View {
        let nodes = canvas.workflow.nodes
        let maxX = max(nodes.map { node in node.x + node.width }.max() ?? 800, 800) + 120
        let maxY = max(nodes.map { node in node.y + WorkflowCanvasViewModel.estimatedHeight(node) }.max() ?? 500, 500) + 120
        let mapWidth: CGFloat = 126
        let mapHeight: CGFloat = 62
        func mapPoint(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: 8 + CGFloat(x / maxX) * mapWidth, y: 8 + CGFloat(y / maxY) * mapHeight)
        }
        let visibleOrigin = CGPoint(
            x: Double(-canvas.offset.width / canvas.scale),
            y: Double(-canvas.offset.height / canvas.scale)
        )
        let visibleSize = CGSize(
            width: Double(viewportSize.width / canvas.scale),
            height: Double(viewportSize.height / canvas.scale)
        )
        let viewRect = CGRect(
            x: 8 + CGFloat(visibleOrigin.x / maxX) * mapWidth,
            y: 8 + CGFloat(visibleOrigin.y / maxY) * mapHeight,
            width: max(8, CGFloat(visibleSize.width / maxX) * mapWidth),
            height: max(6, CGFloat(visibleSize.height / maxY) * mapHeight)
        )
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(CodexTheme.raised.opacity(0.94))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
            ForEach(nodes) { node in
                miniMapNode(node, maxX: maxX, maxY: maxY, mapWidth: mapWidth, mapHeight: mapHeight)
            }
            Rectangle()
                .stroke(CodexTheme.accent.opacity(0.85), lineWidth: 1)
                .background(CodexTheme.accent.opacity(0.08))
                .frame(width: min(viewRect.width, 134), height: min(viewRect.height, 70))
                .offset(x: viewRect.minX, y: viewRect.minY)
        }
        .frame(width: 142, height: 82)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let canvasX = Double((value.location.x - 8) / mapWidth) * maxX
                    let canvasY = Double((value.location.y - 8) / mapHeight) * maxY
                    canvas.center(on: CGPoint(x: canvasX, y: canvasY), in: viewportSize)
                }
        )
        .help("点击或拖动以移动画布视口")
        .accessibilityLabel("画布缩略图，点击跳转")
    }

    private func miniMapNode(
        _ node: WorkflowNode,
        maxX: Double,
        maxY: Double,
        mapWidth: CGFloat,
        mapHeight: CGFloat
    ) -> some View {
        let width = max(5, CGFloat(node.width / maxX) * mapWidth)
        let x = 8 + CGFloat(node.x / maxX) * mapWidth
        let y = 8 + CGFloat(node.y / maxY) * mapHeight
        return RoundedRectangle(cornerRadius: 1.5)
            .fill(canvas.selectedNodeIDs.contains(node.id) ? CodexTheme.secondary : CodexTheme.tertiary.opacity(0.55))
            .frame(width: width, height: 4)
            .position(x: x + width / 2, y: y + 2)
    }

    private func groupView(_ group: WorkflowGroup) -> some View {
        let nodes = canvas.workflow.nodes.filter { group.nodeIDs.contains($0.id) }
        let minX = (nodes.map(\.x).min() ?? 0) - 18
        let minY = (nodes.map(\.y).min() ?? 0) - 34
        let maxX = (nodes.map { $0.x + $0.width }.max() ?? 220) + 18
        let maxY = (nodes.map(\.y).max() ?? 150) + 190
        return VStack(alignment: .leading, spacing: 0) {
            Text(group.title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(CodexTheme.tertiary)
                .padding(.horizontal, 9)
                .padding(.top, 7)
            Spacer()
        }
        .frame(width: CGFloat(maxX - minX) * canvas.scale, height: CGFloat(maxY - minY) * canvas.scale, alignment: .topLeading)
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(CodexTheme.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
        .offset(x: minX * canvas.scale + canvas.offset.width, y: minY * canvas.scale + canvas.offset.height)
        .allowsHitTesting(false)
    }

    private func annotationView(_ annotation: WorkflowAnnotation) -> some View {
        Text(annotation.text)
            .font(.system(size: 10))
            .foregroundStyle(CodexTheme.tertiary)
            .padding(8)
            .frame(width: CGFloat(annotation.width), alignment: .leading)
            .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 6))
            .offset(
                x: CGFloat(annotation.x) * canvas.scale + canvas.offset.width,
                y: CGFloat(annotation.y) * canvas.scale + canvas.offset.height
            )
            .scaleEffect(canvas.scale, anchor: .topLeading)
    }

    /// Nodes in paint order: the selected cards and the connection source are
    /// drawn last so their ports are never buried under an overlapping card.
    private var displayNodes: [WorkflowNode] {
        let nodes = canvas.workflow.nodes
        guard nodes.count > 1 else { return nodes }
        var back: [WorkflowNode] = []
        var front: [WorkflowNode] = []
        for node in nodes {
            if canvas.selectedNodeIDs.contains(node.id) || canvas.connecting?.sourceNodeID == node.id {
                front.append(node)
            } else {
                back.append(node)
            }
        }
        return back + front
    }

    private func nodeView(_ node: WorkflowNode) -> some View {
        let definition = canvas.definition(for: node)
        let state = execution?.run?.state(for: node.id)
        let selected = canvas.selectedNodeIDs.contains(node.id)
        return WorkflowNodeCard(
            node: node,
            definition: definition,
            state: state,
            selected: selected,
            scale: canvas.scale,
            onSelect: { additive in canvas.select(nodeID: node.id, additive: additive) },
            onBeginDrag: { canvas.beginNodeMovement() },
            onDrag: { translation in canvas.moveNodesAbsolute(translation: translation) },
            onEndDrag: {
                canvas.endNodeMovement()
                onWorkflowChange(canvas.workflow)
            },
            onToggleCollapsed: {
                canvas.checkpoint()
                canvas.updateSelectedNode { $0.isCollapsed.toggle() }
                canvas.endNodeMovement()
            },
            onBeginConnection: { portID, point in
                canvas.beginConnection(sourceNodeID: node.id, sourcePortID: portID)
                connectionDragStart = point
                updateDraft(at: point)
            },
            onUpdateConnection: { point in updateDraft(at: point) },
            onEndConnection: { point in
                updateDraft(at: point)
                if let hit = inputPortHitTest(at: point), canvas.connecting != nil {
                    // completeConnection validates the pair and surfaces any
                    // rejection (duplicate edge, cycle, type mismatch) via
                    // lastIssue instead of failing silently.
                    canvas.completeConnection(targetNodeID: hit.nodeID, targetPortID: hit.portID)
                } else if let draft = canvas.connecting,
                          let start = connectionDragStart,
                          hypot(point.x - start.x, point.y - start.y) > 24 {
                    // Dropped into empty space after a real drag: offer the
                    // node menu, then auto-connect the chosen node's input.
                    quickAdd = .connection(
                        sourceNodeID: draft.sourceNodeID,
                        sourcePortID: draft.sourcePortID,
                        point: point
                    )
                    canvas.cancelConnection()
                } else {
                    canvas.cancelConnection()
                }
                connectionDragStart = nil
            },
            onCompleteConnection: { portID in canvas.completeConnection(targetNodeID: node.id, targetPortID: portID) },
            portScreenPoint: { portID, isOutput in
                guard let port = (isOutput ? node.outputs : node.inputs).first(where: { $0.id == portID }) else { return .zero }
                return portPoint(node: node, port: port, isOutput: isOutput)
            }
        )
        .frame(width: CGFloat(node.width))
        .scaleEffect(canvas.scale, anchor: .topLeading)
    }

    private func edgesLayer(visibleEdgeIDs: Set<UUID>) -> some View {
        ZStack {
            ForEach(canvas.workflow.edges.filter { visibleEdgeIDs.contains($0.id) }) { edge in
                if let source = canvas.workflow.node(edge.sourceNodeID),
                   let target = canvas.workflow.node(edge.targetNodeID),
                   let output = source.outputs.first(where: { $0.id == edge.sourcePortID }),
                   let input = target.inputs.first(where: { $0.id == edge.targetPortID }) {
                    let start = portPoint(node: source, port: output, isOutput: true)
                    let end = portPoint(node: target, port: input, isOutput: false)
                    let selected = canvas.selectedEdgeID == edge.id
                    let hovered = hoveredEdgeID == edge.id
                    WorkflowEdgeShape(start: start, end: end)
                        .stroke(
                            selected ? CodexTheme.text : (hovered ? CodexTheme.secondary : CodexTheme.tertiary),
                            lineWidth: selected ? 2.2 : (hovered ? 2.0 : 1.5)
                        )
                        .contentShape(WorkflowEdgeHitShape(start: start, end: end))
                        .onHover { hovering in
                            if hovering { hoveredEdgeID = edge.id } else if hoveredEdgeID == edge.id { hoveredEdgeID = nil }
                        }
                        .onTapGesture { canvas.selectEdge(edge.id) }
                    // Splice point: "+" on the line opens the node menu and
                    // rewires the edge through the chosen node.
                    if selected || hovered {
                        let mid = WorkflowCanvasLayout.edgeMidpoint(start, end)
                        HStack(spacing: 2) {
                            Button {
                                quickAdd = .edge(edge.id, anchor: mid)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(CodexTheme.text)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("在此连线中插入节点")
                            Menu {
                                Button("删除连线", role: .destructive) {
                                    canvas.deleteEdge(edge.id)
                                }
                                Button("断开目标输入端口") {
                                    canvas.disconnectInput(nodeID: edge.targetNodeID, portID: edge.targetPortID)
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(CodexTheme.secondary)
                                    .frame(width: 18, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("连线操作")
                            .accessibilityLabel("连线操作")
                        }
                        .padding(.horizontal, 2)
                        .background(CodexTheme.raised, in: Capsule())
                        .overlay { Capsule().stroke(CodexTheme.border) }
                        .shadow(color: CodexTheme.background.opacity(0.6), radius: 3)
                        .position(mid)
                    }
                }
            }
            if let draft = canvas.connecting,
               let source = canvas.workflow.node(draft.sourceNodeID),
               let output = source.outputs.first(where: { $0.id == draft.sourcePortID }) {
                let start = portPoint(node: source, port: output, isOutput: true)
                let snapTarget = canvas.connectionHoverPort.flatMap { hover in
                    canvas.workflow.node(hover.nodeID)?.inputs.first { $0.id == hover.portID }
                }
                let end = snapTarget.flatMap { port in
                    canvas.workflow.node(canvas.connectionHoverPort?.nodeID ?? UUID())
                        .flatMap { portPoint(node: $0, port: port, isOutput: false) }
                } ?? draft.currentPoint
                let isValid = canvas.connectionHoverValid
                WorkflowEdgeShape(start: start, end: end)
                    .stroke(isValid ? CodexTheme.green : Color(hex: output.kind.portColorHex).opacity(0.9), style: StrokeStyle(lineWidth: 1.8, dash: isValid ? [] : [5, 4]))
                if let hover = canvas.connectionHoverPort,
                   let targetNode = canvas.workflow.node(hover.nodeID),
                   let input = targetNode.inputs.first(where: { $0.id == hover.portID }) {
                    let center = portPoint(node: targetNode, port: input, isOutput: false)
                    let hoverColor = isValid ? CodexTheme.green : Color.red
                    Circle()
                        .fill(hoverColor.opacity(0.25))
                        .overlay { Circle().stroke(hoverColor, lineWidth: 1.5) }
                        .frame(width: 20, height: 20)
                        .position(center)
                }
            }
        }
        .allowsHitTesting(true)
    }

    private func updateDraft(at point: CGPoint) {
        let hovered = inputPortHitTest(at: point)
        var valid = false
        if let hovered,
           let draft = canvas.connecting {
            valid = canvas.canConnect(
                sourceNodeID: draft.sourceNodeID,
                sourcePortID: draft.sourcePortID,
                targetNodeID: hovered.nodeID,
                targetPortID: hovered.portID
            )
        }
        canvas.updateConnection(to: point, hoveredPort: hovered, hoveredValid: valid)
    }

    private func handleConnectionTap(at location: CGPoint) {
        guard canvas.connecting != nil else { return }
        if let hit = inputPortHitTest(at: location) {
            canvas.completeConnection(targetNodeID: hit.nodeID, targetPortID: hit.portID)
        } else {
            canvas.cancelConnection()
        }
    }

    private func inputPortHitTest(at point: CGPoint) -> (nodeID: UUID, portID: String)? {
        WorkflowCanvasLayout.inputPort(
            at: point,
            workflow: canvas.workflow,
            scale: canvas.scale,
            offset: canvas.offset
        )
    }

    private func portPoint(node: WorkflowNode, port: WorkflowPort, isOutput: Bool) -> CGPoint {
        let point = WorkflowCanvasLayout.portCenter(node: node, portID: port.id, isOutput: isOutput) ?? CGPoint(x: node.x, y: node.y)
        return CGPoint(
            x: point.x * canvas.scale + canvas.offset.width,
            y: point.y * canvas.scale + canvas.offset.height
        )
    }

    private var backgroundDragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if backgroundDragMode == nil {
                    let modifiers = NSApp.currentEvent?.modifierFlags ?? []
                    let marquee = modifiers.contains(.shift) || modifiers.contains(.command)
                    backgroundDragMode = isSpacePressed || !marquee ? .pan : .marquee
                    if backgroundDragMode == .pan {
                        panStartOffset = canvas.offset
                    }
                }

                switch backgroundDragMode {
                case .pan:
                    let start = panStartOffset ?? canvas.offset
                    canvas.offset = CGSize(
                        width: start.width + value.translation.width,
                        height: start.height + value.translation.height
                    )
                case .marquee:
                    marquee = CGRect(
                        x: min(value.startLocation.x, value.location.x),
                        y: min(value.startLocation.y, value.location.y),
                        width: abs(value.location.x - value.startLocation.x),
                        height: abs(value.location.y - value.startLocation.y)
                    )
                case nil:
                    break
                }
            }
            .onEnded { _ in
                switch backgroundDragMode {
                case .pan:
                    canvas.finishViewportChange()
                case .marquee:
                    if let marquee { canvas.selectNodes(in: marquee) }
                case nil:
                    break
                }
                panStartOffset = nil
                backgroundDragMode = nil
                marquee = nil
            }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if magnificationStartScale == nil {
                    magnificationStartScale = canvas.scale
                }
                let start = magnificationStartScale ?? canvas.scale
                let dampened = pow(Double(value), 0.55)
                canvas.setScale(start * dampened, anchor: centerAnchor)
            }
            .onEnded { _ in
                magnificationStartScale = nil
                canvas.finishViewportChange()
            }
    }

    @ViewBuilder
    private var bottomInspector: some View {
        VStack(spacing: 0) {
            inspectorHeader
            if !isInspectorCollapsed {
                Divider().overlay(CodexTheme.border)
                if let node = canvas.selectedNode {
                    nodeInspector(node)
                } else {
                    inspectorEmptyState
                }
            }
        }
        .frame(height: isInspectorCollapsed ? 36 : inspectorHeight)
        .background(CodexTheme.inspector)
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(CodexTheme.border)
                    .frame(height: 1)
                Rectangle()
                    .fill(Color.clear)
                    .frame(height: 7)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { value in
                                if inspectorResizeStart == nil {
                                    inspectorResizeStart = inspectorHeight
                                    if isInspectorCollapsed { setInspectorCollapsed(false) }
                                }
                                let start = inspectorResizeStart ?? 232
                                inspectorHeight = min(460, max(132, start - value.translation.height))
                            }
                            .onEnded { _ in inspectorResizeStart = nil }
                    )
                    .help("上下拖动以调整检查器高度")
                    .accessibilityLabel("调整节点检查器高度")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("底部节点检查器")
    }

    private var inspectorHeader: some View {
        HStack(spacing: 10) {
            Button {
                setInspectorCollapsed(!isInspectorCollapsed)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isInspectorCollapsed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 12)
                    Text("节点检查器")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isInspectorCollapsed ? "展开节点检查器" : "折叠节点检查器")
            .accessibilityLabel(isInspectorCollapsed ? "展开节点检查器" : "折叠节点检查器")

            if let node = canvas.selectedNode {
                Text(node.title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .lineLimit(1)
                Text(canvas.definition(for: node)?.category ?? "自定义")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
            } else {
                Text("未选择节点")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
            }

            Spacer()

            if !isInspectorCollapsed {
                HStack(spacing: 2) {
                    inspectorTabButton("设置", tab: .settings)
                    inspectorTabButton("输入 / 输出", tab: .inputOutput)
                    inspectorTabButton("日志", tab: .logs)
                }
            }

            Button {
                if let node = canvas.selectedNode {
                    canvas.select(nodeID: node.id)
                    canvas.focusNode(node.id, in: viewportSize)
                }
            } label: {
                Image(systemName: "scope")
                    .font(.system(size: 10))
                    .frame(width: 24, height: 23)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(canvas.selectedNode == nil)
            .help("在画布中定位选中节点")
            .accessibilityLabel("在画布中定位节点")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func inspectorTabButton(_ title: String, tab target: WorkflowInspectorTab) -> some View {
        Button {
            selectedTab = target
            if isInspectorCollapsed { setInspectorCollapsed(false) }
        } label: {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(selectedTab == target ? CodexTheme.text : CodexTheme.tertiary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(selectedTab == target ? CodexTheme.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private var inspectorEmptyState: some View {
        ViewThatFits(in: .horizontal) {
            inspectorEmptyState(showResizeHint: true)
            inspectorEmptyState(showResizeHint: false)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inspectorEmptyState(showResizeHint: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12))
                .foregroundStyle(CodexTheme.tertiary)
            Text("选择画布中的节点以编辑参数、查看输入输出和运行日志。")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.tertiary)
                .lineLimit(1)
            Spacer(minLength: 12)
            if showResizeHint {
                Text("检查器位于画布下方，可拖动顶边调整高度")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary.opacity(0.8))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    private func setInspectorCollapsed(_ collapsed: Bool) {
        if reduceMotion {
            isInspectorCollapsed = collapsed
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                isInspectorCollapsed = collapsed
            }
        }
    }

    @ViewBuilder
    private func nodeInspector(_ node: WorkflowNode) -> some View {
        WorkflowNodeInspector(
            node: Binding(
                get: { canvas.workflow.nodes.first { $0.id == node.id } ?? node },
                set: { newValue in
                    guard let index = canvas.workflow.nodes.firstIndex(where: { $0.id == node.id }) else { return }
                    canvas.checkpoint()
                    canvas.workflow.nodes[index] = newValue
                    canvas.finishViewportChange()
                }
            ),
            definition: canvas.definition(for: node),
            runState: execution?.run?.state(for: node.id),
            executionRecords: execution?.executionRecords.filter { $0.nodeID == node.id } ?? [],
            executionArtifactURL: { [weak execution] path in execution?.executionArtifactURL(relativePath: path) },
            validationIssues: execution?.validationIssues.filter { $0.nodeID == node.id } ?? [],
            selectedTab: $selectedTab,
            modelProfiles: execution?.modelProfiles ?? [],
            resolveFile: { ref in resolveRunFile(ref) },
            workflow: canvas.workflow,
            onConnectInput: { portID, sourceNodeID, sourcePortID in
                canvas.connect(
                    sourceNodeID: sourceNodeID,
                    sourcePortID: sourcePortID,
                    targetNodeID: node.id,
                    targetPortID: portID
                )
            },
            onDisconnectInput: { portID in canvas.disconnectInput(nodeID: node.id, portID: portID) },
            onSaveToNotes: { title, content in saveReportToNotes(title: title, content: content) },
            runID: execution?.run?.id,
            onReferenceToChat: onReferenceToChat,
            onOpenCheckpoint: { request in
                presentedCheckpoint = request
            },
            onViewNodeContext: { packet in
                nodeContextPacket = packet
            },
            checkpointRequest: execution?.pendingCheckpoints.first { $0.nodeID == node.id }
        )
    }
}

private struct WorkflowScrollWheelCapture: NSViewRepresentable {
    let onPan: (CGSize) -> Void

    func makeNSView(context: Context) -> ScrollWheelCaptureNSView {
        let view = ScrollWheelCaptureNSView()
        view.onPan = onPan
        return view
    }

    func updateNSView(_ nsView: ScrollWheelCaptureNSView, context: Context) {
        nsView.onPan = onPan
    }

    final class ScrollWheelCaptureNSView: NSView {
        var onPan: ((CGSize) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Keep this transparent layer out of normal pointer hit testing.
            // Only wheel events are routed to it; all clicks and drags pass
            // through to the background, cards, ports, and controls below.
            guard NSApp.currentEvent?.type == .scrollWheel, bounds.contains(point) else { return nil }
            return self
        }

        override func scrollWheel(with event: NSEvent) {
            var deltaX = event.scrollingDeltaX
            var deltaY = event.scrollingDeltaY
            if !event.hasPreciseScrollingDeltas {
                deltaX *= 12
                deltaY *= 12
            }
            if event.modifierFlags.contains(.shift), deltaX == 0 {
                deltaX = deltaY
                deltaY = 0
            }
            guard deltaX != 0 || deltaY != 0 else { return }
            onPan?(CGSize(width: deltaX, height: deltaY))
        }
    }
}

private struct CanvasRightClickCapture: NSViewRepresentable {
    let onRightClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> RightClickCaptureNSView {
        let view = RightClickCaptureNSView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: RightClickCaptureNSView, context: Context) {
        nsView.onRightClick = onRightClick
    }

    final class RightClickCaptureNSView: NSView {
        var onRightClick: ((CGPoint) -> Void)?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown else { return nil }
            return bounds.contains(point) ? self : nil
        }

        override func rightMouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            onRightClick?(point)
        }
    }
}

private struct WorkflowDotGrid: View {
    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                let spacing: CGFloat = 20
                var path = Path()
                for x in stride(from: 0, through: size.width, by: spacing) {
                    for y in stride(from: 0, through: size.height, by: spacing) {
                        path.addEllipse(in: CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                context.fill(path, with: .color(CodexTheme.tertiary.opacity(0.28)))
            }
        }
        .background(WorkflowCanvasColors.background)
        .allowsHitTesting(false)
    }
}

@MainActor
enum WorkflowCanvasColors {
    static var background: Color { CodexTheme.background }
}

struct WorkflowEdgeShape: Shape {
    let start: CGPoint
    let end: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        let delta = max(45, abs(end.x - start.x) * 0.45)
        path.addCurve(to: end, control1: CGPoint(x: start.x + delta, y: start.y), control2: CGPoint(x: end.x - delta, y: end.y))
        return path
    }
}

struct WorkflowEdgeHitShape: Shape {
    let start: CGPoint
    let end: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = WorkflowEdgeShape(start: start, end: end).path(in: rect)
        return path.strokedPath(StrokeStyle(lineWidth: 14, lineCap: .round))
    }
}

private struct WorkflowNodeCard: View {
    let node: WorkflowNode
    let definition: WorkflowNodeDefinition?
    let state: WorkflowNodeRunState?
    let selected: Bool
    let scale: Double
    let onSelect: (Bool) -> Void
    let onBeginDrag: () -> Void
    let onDrag: (CGSize) -> Void
    let onEndDrag: () -> Void
    let onToggleCollapsed: () -> Void
    let onBeginConnection: (String, CGPoint) -> Void
    let onUpdateConnection: (CGPoint) -> Void
    let onEndConnection: (CGPoint) -> Void
    let onCompleteConnection: (String) -> Void
    let portScreenPoint: (String, Bool) -> CGPoint

    @State private var previousTranslation = CGSize.zero
    @State private var canvasConnectingStart: CGPoint?
    @State private var didBeginConnectionDrag = false
    @State private var hoveredPortID: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Button { onToggleCollapsed() } label: {
                    Image(systemName: node.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(CodexTheme.tertiary)
                        .frame(width: 12, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(node.isCollapsed ? "展开节点端口" : "折叠节点端口")
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Image(systemName: definition?.symbol ?? "square.grid.2x2")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.secondary)
                Text(node.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(cardPrimaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let state {
                    Text(statusText(state.status))
                        .font(.system(size: 8.5))
                        .foregroundStyle(statusColor)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(cardHeaderFill)

            if !node.isCollapsed {
                VStack(spacing: 0) {
                    ForEach(node.inputs) { input in
                        portRow(input, isOutput: false)
                    }
                    ForEach(node.outputs) { output in
                        portRow(output, isOutput: true)
                    }
                }
                .padding(.vertical, 5)
            }

            if let state {
                VStack(alignment: .leading, spacing: 3) {
                    if !state.detail.isEmpty {
                        Text(state.detail)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                            .lineLimit(1)
                    }
                    if state.status == .running {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let started = state.startedAt ?? context.date
                            let elapsed = max(0, Int(context.date.timeIntervalSince(started)))
                            HStack(spacing: 5) {
                                Text("已运行 \(elapsed) 秒")
                                    .monospacedDigit()
                                if let tail = state.log.last, !tail.isEmpty {
                                    Text(tail)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }
                        .font(.system(size: 8.5))
                        .foregroundStyle(CodexTheme.blue)
                    } else if state.status == .awaitingApproval,
                              let tail = state.log.last, !tail.isEmpty {
                        Text(tail)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.orange)
                            .lineLimit(2)
                    } else if state.status == .failed, let error = state.error {
                        Text(error)
                            .font(.system(size: 8.5))
                            .foregroundStyle(.red)
                            .lineLimit(2)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.bottom, 7)
            }
        }
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(cardBorder(selected: selected), lineWidth: selected ? 1.6 : 0.9)
        }
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10),
            radius: colorScheme == .dark ? 8 : 5,
            y: colorScheme == .dark ? 3 : 2
        )
        .compositingGroup()
        .onTapGesture { onSelect(false) }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("canvas"))
                .onChanged { value in
                    if previousTranslation == .zero {
                        if !selected { onSelect(false) }
                        onBeginDrag()
                    }
                    previousTranslation = value.translation
                    onDrag(value.translation)
                }
                .onEnded { _ in
                    previousTranslation = .zero
                    onEndDrag()
                }
        )
    }

    private func portRow(_ port: WorkflowPort, isOutput: Bool) -> some View {
        HStack(spacing: 7) {
            if !isOutput {
                portCircle(port, isOutput: false)
            }
            Image(systemName: port.kind.symbol)
                .font(.system(size: 8))
                .foregroundStyle(CodexTheme.tertiary)
            Text(port.name)
                .font(.system(size: 9.5))
                .foregroundStyle(CodexTheme.secondary)
            Spacer(minLength: 4)
            if isOutput {
                Text(port.kind.displayName)
                    .font(.system(size: 8))
                    .foregroundStyle(CodexTheme.tertiary)
                portCircle(port, isOutput: true)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
    }

    private func portCircle(_ port: WorkflowPort, isOutput: Bool) -> some View {
        let color = Color(hex: port.kind.portColorHex)
        let key = "\(isOutput ? "out" : "in"):\(port.id)"
        let hovered = hoveredPortID == key
        // Hover enlarges the port (and shows "+" on outputs) so grabbing a
        // connection start or landing a drop target feels deterministic.
        let side: CGFloat = hovered ? 16 : 10
        return Circle()
            .fill(color.opacity(hovered ? 0.38 : 0.22))
            .overlay { Circle().stroke(color, lineWidth: hovered ? 2 : 1.6) }
            .overlay {
                if hovered && isOutput {
                    Image(systemName: "plus")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(CodexTheme.text)
                }
            }
            .frame(width: side, height: side)
            .contentShape(Circle().inset(by: hovered ? -10 : -7))
            .onHover { hovering in
                if hovering { hoveredPortID = key } else if hoveredPortID == key { hoveredPortID = nil }
            }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("canvas"))
                    .onChanged { value in
                        if isOutput {
                            if !didBeginConnectionDrag {
                                didBeginConnectionDrag = true
                                canvasConnectingStart = value.startLocation
                                onBeginConnection(port.id, value.location)
                            } else {
                                onUpdateConnection(value.location)
                            }
                        }
                    }
                    .onEnded { value in
                        if isOutput, didBeginConnectionDrag {
                            onEndConnection(value.location)
                        }
                        canvasConnectingStart = nil
                        didBeginConnectionDrag = false
                    }
            )
            .onTapGesture {
                if isOutput {
                    let center = portScreenPoint(port.id, true)
                    onBeginConnection(port.id, center)
                } else {
                    onCompleteConnection(port.id)
                }
            }
            .help(isOutput ? "拖到输入端口建立连线；拖到空白处添加并连接新节点" : "点击连接已选中的输出端口")
    }

    private var cardSurface: Color {
        colorScheme == .dark ? CodexTheme.raised : CodexTheme.input
    }

    private var cardHeaderFill: Color {
        colorScheme == .dark ? CodexTheme.hover : Color.black.opacity(0.035)
    }

    private var cardPrimaryText: Color {
        colorScheme == .dark ? CodexTheme.text : Color(red: 0.075, green: 0.071, blue: 0.063)
    }

    private func cardBorder(selected: Bool) -> Color {
        if selected {
            return colorScheme == .dark ? CodexTheme.secondary : Color.black.opacity(0.62)
        }
        return colorScheme == .dark ? CodexTheme.strongBorder : Color.black.opacity(0.20)
    }

    private var statusColor: Color {
        guard let state else { return CodexTheme.tertiary.opacity(0.65) }
        return switch state.status {
        case .succeeded: CodexTheme.green
        case .running: CodexTheme.blue
        case .failed: Color.red
        case .skipped, .cancelled, .interrupted: CodexTheme.tertiary
        case .awaitingApproval, .awaitingCheckpoint: CodexTheme.orange
        case .queued, .idle: CodexTheme.tertiary
        }
    }

    private func statusText(_ status: WorkflowNodeStatus) -> String {
        switch status {
        case .idle: "待配置"
        case .queued: "等待"
        case .running: "运行中"
        case .succeeded: "完成"
        case .failed: "失败"
        case .skipped: "跳过"
        case .awaitingApproval: "待批准"
        case .awaitingCheckpoint: "待补充"
        case .cancelled: "取消"
        case .interrupted: "已中断"
        }
    }
}

private enum WorkflowInspectorTab {
    case settings
    case inputOutput
    case logs
}

private struct WorkflowNodeInspector: View {
    @Binding var node: WorkflowNode
    let definition: WorkflowNodeDefinition?
    let runState: WorkflowNodeRunState?
    var executionRecords: [ResearchExecutionRecord] = []
    let executionArtifactURL: (String) -> URL?
    let validationIssues: [WorkflowValidationIssue]
    @Binding var selectedTab: WorkflowInspectorTab
    var modelProfiles: [ModelProfile] = []
    var resolveFile: (WorkflowFileRef) -> URL? = { _ in nil }
    /// Explicit input binding UI: choose which upstream output feeds each
    /// input port, or detach it so the fixed parameter value applies.
    var workflow: ResearchWorkflow?
    var onConnectInput: ((String, UUID, String) -> Void)?
    var onDisconnectInput: ((String) -> Void)?
    var onSaveToNotes: ((String, String) -> String)?
    var runID: UUID?
    var onReferenceToChat: ((CanvasContextReference) -> Void)?
    var onOpenCheckpoint: ((WorkflowCheckpointRequest) -> Void)?
    var onViewNodeContext: ((AgentContextPacket) -> Void)?
    var checkpointRequest: WorkflowCheckpointRequest?
    @State private var expandedValues = Set<String>()
    @State private var noteFeedback: String?

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                Group {
                    if node.kind == "checkpoint" || runState?.contextPacket != nil {
                        checkpointAndContextSection
                    }
                    if selectedTab == .inputOutput {
                        if proxy.size.width < 620 {
                            VStack(alignment: .leading, spacing: 14) {
                                inputsSection
                                outputsSection
                            }
                        } else {
                            HStack(alignment: .top, spacing: 24) {
                                inputsSection.frame(maxWidth: .infinity, alignment: .leading)
                                outputsSection.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    } else if selectedTab == .logs {
                        logsSection
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if proxy.size.width < 700 {
                        VStack(alignment: .leading, spacing: 14) {
                            parametersSection
                            executionSection
                        }
                    } else {
                        HStack(alignment: .top, spacing: 26) {
                            parametersSection
                                .frame(maxWidth: .infinity, alignment: .leading)
                            executionSection
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(CodexTheme.inspector)
    }

    @ViewBuilder
    private var checkpointAndContextSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let request = checkpointRequest {
                HStack(spacing: 8) {
                    Label("等待补充资料或确认", systemImage: "hand.raised.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(CodexTheme.orange)
                    Spacer()
                    CodexButton(title: "处理检查点", style: .primary, compact: true) {
                        onOpenCheckpoint?(request)
                    }
                }
                .padding(9)
                .background(CodexTheme.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.orange.opacity(0.28)) }
            } else if let checkpoint = runState?.checkpoint {
                VStack(alignment: .leading, spacing: 4) {
                    Text(checkpoint.decision == nil ? "检查点等待记录" : "检查点已处理")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(CodexTheme.secondary)
                    if let decision = checkpoint.decision {
                        Text(decision.stopped ? "已停止；仅下游分支取消，上游产物保留。" : "指导：\(decision.instruction.isEmpty ? "（无）" : decision.instruction)")
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.secondary)
                            .lineLimit(3)
                        if !decision.materials.isEmpty {
                            Text(decision.materials.map { "\($0.kind.displayName) · \($0.title)" }.joined(separator: "\n"))
                                .font(.system(size: 8.5))
                                .foregroundStyle(CodexTheme.tertiary)
                                .lineLimit(4)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
            }

            if let packet = runState?.contextPacket {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本次节点上下文")
                            .font(.system(size: 10, weight: .medium))
                        Text("\(packet.blocks.count) 块 · ≈\(packet.estimatedTokens) tokens · \(packet.truncated ? "有截断" : "未截断")")
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    Spacer()
                    CodexButton(title: "查看", systemImage: "list.bullet.rectangle", compact: true) {
                        onViewNodeContext?(packet)
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    private var parametersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            inspectorField("节点名称") {
                TextField("名称", text: $node.title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(8)
                    .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            }

            if let note = definition?.availabilityNote, !(definition?.isAvailable ?? true) {
                Label(note, systemImage: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.orange)
            }

            if let workflow, !node.inputs.isEmpty {
                inputBindingSection(workflow)
            }

            ForEach(Array(node.parameters.keys.sorted()), id: \.self) { key in
                if !isPolicyParameter(key) {
                    if key == "model_profile_id" {
                        modelProfileField
                    } else if key == "delivery_type" {
                        deliveryTypeField
                    } else {
                        parameterField(key)
                    }
                }
            }
        }
    }

    /// Explicit per-port binding: shows where each input comes from (an
    /// upstream output or the fixed parameter value) and lets the user
    /// re-point or detach it without touching the canvas.
    @ViewBuilder
    private func inputBindingSection(_ workflow: ResearchWorkflow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CodexSectionLabel(text: "输入绑定")
            ForEach(node.inputs) { input in
                let edge = workflow.edges.first { $0.targetNodeID == node.id && $0.targetPortID == input.id }
                let fixedValue = node.parameters[input.id]?.stringValue
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Circle().fill(Color(hex: input.kind.portColorHex)).frame(width: 7, height: 7)
                        Text(input.name)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(CodexTheme.text)
                        Text(input.kind.displayName)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                        Spacer(minLength: 6)
                        if let edge,
                           let source = workflow.node(edge.sourceNodeID),
                           let output = source.outputs.first(where: { $0.id == edge.sourcePortID }) {
                            Text("← \(source.title) · \(output.name)")
                                .font(.system(size: 9))
                                .foregroundStyle(CodexTheme.green)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                            Button {
                                onDisconnectInput?(input.id)
                            } label: {
                                Image(systemName: "unlink")
                                    .font(.system(size: 9))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("断开连线，改用固定值")
                            .fixedSize()
                        } else {
                            Menu {
                                let options = upstreamOptions(for: input, in: workflow)
                                if options.isEmpty {
                                    Text("暂无兼容的上游输出")
                                }
                                ForEach(options) { option in
                                    Button("\(option.nodeTitle) · \(option.portName)") {
                                        onConnectInput?(input.id, option.nodeID, option.portID)
                                    }
                                }
                            } label: {
                                Label("引用上游", systemImage: "arrow.down.circle")
                                    .font(.system(size: 9))
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            if let fixedValue, !fixedValue.isEmpty {
                                Text("固定值：\(fixedValue)")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .lineLimit(1)
                            } else if input.isRequired {
                                Text("未连接")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(CodexTheme.orange)
                            }
                        }
                    }
                }
                .padding(8)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
            }
            Text("未连接的输入使用节点参数中的固定值；连线后优先使用上游输出。")
                .font(.system(size: 9))
                .foregroundStyle(CodexTheme.tertiary)
        }
    }

    /// Upstream outputs that would pass validation for this input port.
    private func upstreamOptions(for input: WorkflowPort, in workflow: ResearchWorkflow) -> [UpstreamOption] {
        return workflow.nodes.flatMap { candidate -> [UpstreamOption] in
            guard candidate.id != node.id else { return [] }
            return candidate.outputs.compactMap { output -> UpstreamOption? in
                guard input.kind.accepts(output.kind),
                      WorkflowGraph.canConnect(
                          source: candidate,
                          sourcePortID: output.id,
                          target: node,
                          targetPortID: input.id,
                          workflow: workflow
                      ) == nil else { return nil }
                return UpstreamOption(
                    nodeID: candidate.id,
                    portID: output.id,
                    nodeTitle: candidate.title,
                    portName: output.name
                )
            }
        }
    }

    private struct UpstreamOption: Identifiable {
        let nodeID: UUID
        let portID: String
        let nodeTitle: String
        let portName: String
        var id: String { "\(nodeID.uuidString).\(portID)" }
    }

    /// Dropdown instead of a bare UUID text field: pick a configured model
    /// service or fall back to the global selection.
    private var modelProfileField: some View {
        inspectorField("模型配置") {
            Picker("模型配置", selection: stringBinding("model_profile_id")) {
                Text("跟随全局选择").tag("")
                ForEach(modelProfiles) { profile in
                    Text("\(profile.name) · \(profile.modelID)").tag(profile.id.uuidString)
                }
                if let current = node.parameters["model_profile_id"]?.stringValue,
                   !current.isEmpty,
                   !modelProfiles.contains(where: { $0.id.uuidString == current }) {
                    Text("未知配置（\(current.prefix(8))…）").tag(current)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
    }

    private var deliveryTypeField: some View {
        inspectorField("交付类型") {
            Picker("交付类型", selection: stringBinding("delivery_type")) {
                ForEach(WorkflowDeliveryType.allCases) { type in
                    Text(type.displayName).tag(type.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var executionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            policySection

            if !validationIssues.isEmpty {
                ForEach(validationIssues) { issue in
                    Label(issue.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.red.opacity(0.9))
                }
            }

            if let runState {
                VStack(alignment: .leading, spacing: 7) {
                    CodexSectionLabel(text: "运行状态")
                    Text(runState.detail)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                    if let error = runState.error {
                        Text(error).font(.system(size: 10)).foregroundStyle(.red)
                    }
                    ForEach(Array(runState.outputs.keys.sorted()), id: \.self) { key in
                        HStack {
                            Text(key).font(.system(size: 9.5, design: .monospaced))
                            Spacer()
                            Text(runState.outputs[key]?.summary ?? "")
                                .font(.system(size: 9))
                                .foregroundStyle(CodexTheme.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            if !executionRecords.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    CodexSectionLabel(text: "科研执行 · 最近记录")
                    ForEach(executionRecords.prefix(3)) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(record.status.displayName)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(record.status == .succeeded ? CodexTheme.green : CodexTheme.secondary)
                                Spacer()
                                if let exitCode = record.exitCode {
                                    Text("退出码 \(exitCode)")
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                                if let duration = record.duration {
                                    Text(String(format: "%.1fs", duration))
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                            }
                            if let error = record.errorMessage, !error.isEmpty {
                                Text(error).font(.system(size: 9)).foregroundStyle(CodexTheme.orange).lineLimit(3)
                            }
                            ForEach(record.artifacts.prefix(3), id: \.self) { path in
                                Button {
                                    revealExecutionArtifact(path)
                                } label: {
                                    Label((path as NSString).lastPathComponent, systemImage: "doc.text")
                                        .font(.system(size: 9))
                                        .lineLimit(1)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(CodexTheme.secondary)
                            }
                        }
                        .padding(8)
                        .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }

    private func revealExecutionArtifact(_ path: String) {
        guard let url = executionArtifactURL(path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @ViewBuilder
    private var inputsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            CodexSectionLabel(text: "输入")
            if let inputs = runState?.inputs, !inputs.isEmpty {
                ForEach(Array(inputs.keys.sorted()), id: \.self) { key in
                    valueDisclosure(key: key, value: inputs[key])
                }
            } else {
                Text("本次运行尚未记录输入。上游执行后，这里会显示真实值。")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.tertiary)
            }
        }
    }

    @ViewBuilder
    private var outputsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            CodexSectionLabel(text: "输出")
            if let outputs = runState?.outputs, !outputs.isEmpty {
                if let content = primaryMarkdownContent {
                    HStack(spacing: 8) {
                        CodexButton(title: "PDF", systemImage: "doc.richtext", compact: true) {
                            exportMarkdown(content, format: .pdf)
                        }
                        CodexButton(title: "HTML", systemImage: "safari", compact: true) {
                            exportMarkdown(content, format: .html)
                        }
                        if RoadmapParser.parse(markdown: content) != nil {
                            CodexButton(title: "路线图", systemImage: "point.3.connected.trianglepath.dotted", compact: true) {
                                exportRoadmap(content)
                            }
                        }
                        if let onSaveToNotes {
                            CodexButton(title: "存为笔记", systemImage: "note.text", compact: true) {
                                noteFeedback = onSaveToNotes(node.title, content)
                            }
                        }
                        if let onReferenceToChat,
                           let portID = primaryTextOutputPortID,
                           let value = runState?.outputs[portID] {
                            CodexButton(title: "引用到对话", systemImage: "text.bubble", compact: true) {
                                onReferenceToChat(makeCanvasReference(portID: portID, value: value))
                            }
                        }
                    }
                    if let noteFeedback {
                        Text(noteFeedback)
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                }
                ForEach(Array(outputs.keys.sorted()), id: \.self) { key in
                    valueDisclosure(key: key, value: outputs[key], referenceable: true)
                }
            } else {
                Text("节点完成后显示输出。")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.tertiary)
            }
        }
    }

    private func makeCanvasReference(portID: String, value: WorkflowValue) -> CanvasContextReference {
        var readableText: String?
        if case .fileRefs(let files) = value.payload {
            for file in files {
                let lower = file.fileName.lowercased()
                guard lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || lower.hasSuffix(".txt"),
                      let url = resolveFile(file),
                      let text = try? String(contentsOf: url, encoding: .utf8),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                readableText = text
                break
            }
        }
        return CanvasReferenceBuilder.make(
            title: "画布 · \(node.title) · \(portID)",
            value: value,
            source: AgentContextSource(
                projectID: workflow?.projectID,
                workflowID: workflow?.id,
                nodeID: node.id,
                runID: value.source?.runID ?? runID,
                portID: portID
            ),
            readableText: readableText
        )
    }

    private var primaryTextOutputPortID: String? {
        guard let outputs = runState?.outputs else { return nil }
        for key in outputs.keys.sorted() {
            if case .markdown? = outputs[key]?.payload { return key }
            if case .text? = outputs[key]?.payload { return key }
        }
        return nil
    }

    private var primaryMarkdownContent: String? {
        guard let outputs = runState?.outputs else { return nil }
        let keys = outputs.keys.sorted()
        for key in keys {
            guard let value = outputs[key] else { continue }
            switch value.payload {
            case .markdown(let text), .text(let text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            default: continue
            }
        }
        for key in keys {
            guard let value = outputs[key], case .fileRefs(let files) = value.payload else { continue }
            for file in files {
                let lower = file.fileName.lowercased()
                guard lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || lower.hasSuffix(".txt") else { continue }
                if let url = resolveFile(file),
                   let text = try? String(contentsOf: url, encoding: .utf8),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            }
        }
        return nil
    }

    private enum ExportFormat { case pdf, html }

    private func sanitizedBaseName() -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = node.title.unicodeScalars.map { invalid.contains($0) ? "_" : Character($0) }
        let trimmed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? "report" : String(trimmed.prefix(120))
    }

    private func exportMarkdown(_ content: String, format: ExportFormat) {
        let base = sanitizedBaseName()
        switch format {
        case .pdf:
            do {
                let data = try MarkdownPDFRenderer.render(markdown: content, title: node.title)
                _ = ResearchExport.save(
                    data,
                    suggestedName: "\(base).pdf",
                    types: [.pdf],
                    message: "导出节点报告为 PDF"
                )
            } catch {
                ResearchExport.presentError(error.localizedDescription)
            }
        case .html:
            let html = MarkdownHTMLRenderer.render(markdown: content, title: node.title)
            _ = ResearchExport.save(
                Data(html.utf8),
                suggestedName: "\(base).html",
                types: [.html],
                message: "导出节点报告为 HTML"
            )
        }
    }

    private func exportRoadmap(_ content: String) {
        guard let roadmap = RoadmapParser.parse(markdown: content) else {
            ResearchExport.presentError("未在报告中检测到逆合成路线（含 → 的步骤链）。")
            return
        }
        do {
            let data = try RoadmapPDFRenderer.render(roadmap, title: node.title)
            _ = ResearchExport.save(
                data,
                suggestedName: "\(sanitizedBaseName())-路线图.pdf",
                types: [.pdf],
                message: "导出逆合成路线图 PDF"
            )
        } catch {
            ResearchExport.presentError(error.localizedDescription)
        }
    }

    private func valueDisclosure(key: String, value: WorkflowValue?, referenceable: Bool = false) -> some View {
        let expanded = expandedValues.contains(key)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Button {
                    if expanded { expandedValues.remove(key) } else { expandedValues.insert(key) }
                } label: {
                    HStack {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 7))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text(key).font(.system(size: 9.5, design: .monospaced))
                        Spacer()
                        Text(value?.summary ?? "无值").font(.system(size: 9)).lineLimit(1)
                    }
                    .foregroundStyle(CodexTheme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if referenceable, let value, let onReferenceToChat {
                    Button {
                        onReferenceToChat(makeCanvasReference(portID: key, value: value))
                    } label: {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("把 \(key) 输出定向引用到对话")
                    .accessibilityLabel("引用输出 \(key) 到对话")
                }
            }
            if expanded {
                Text(value.map(WorkflowValueText.render) ?? "无值")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(CodexTheme.pressedFill, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(8)
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private var logsSection: some View {
        if let logs = runState?.log, !logs.isEmpty {
            ForEach(Array(logs.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .top, spacing: 7) {
                    Text(String(format: "%02d", index + 1))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.tertiary.opacity(0.6))
                    Text(line)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                        .textSelection(.enabled)
                }
            }
        } else {
            Text("暂无日志。运行节点后，读取、模型和审批记录会出现在这里。")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.tertiary)
        }
    }

    @ViewBuilder
    private func parameterField(_ key: String) -> some View {
        if let value = node.parameters[key] {
            VStack(alignment: .leading, spacing: 5) {
                Text(displayName(key))
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
                switch value {
                case .string:
                    // Literal text (text_input node) carries whole reports, so
                    // give it a vertical multi-line editor.
                    TextField(
                        displayName(key),
                        text: stringBinding(key),
                        axis: key == "text" || key == "prompt" || key == "requirements" ? .vertical : .horizontal
                    )
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                        .lineLimit(key == "text" || key == "prompt" || key == "requirements" ? 3...10 : 3...6)
                        .padding(8)
                        .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
                case .stringArray:
                    if key == "allowed_materials" {
                        checkpointMaterialKindsField
                    }
                case .int:
                    TextField("数值", value: intBinding(key), format: .number)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                        .padding(8)
                        .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
                case .bool:
                    Toggle(displayName(key), isOn: boolBinding(key))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                default:
                    Text(String(describing: value))
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                }
            }
        }
    }

    private var checkpointMaterialKindsField: some View {
        let selected = Set(node.parameters["allowed_materials"]?.stringArrayValue ?? [])
        return HStack(spacing: 6) {
            ForEach(WorkflowCheckpointMaterialKind.allCases) { kind in
                Button {
                    var updated = selected
                    if updated.contains(kind.rawValue) {
                        updated.remove(kind.rawValue)
                    } else {
                        updated.insert(kind.rawValue)
                    }
                    node.parameters["allowed_materials"] = .stringArray(
                        WorkflowCheckpointMaterialKind.allCases.map(\.rawValue).filter { updated.contains($0) }
                    )
                } label: {
                    Text(kind.displayName)
                        .font(.system(size: 9))
                        .foregroundStyle(selected.contains(kind.rawValue) ? CodexTheme.selectedText : CodexTheme.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(selected.contains(kind.rawValue) ? CodexTheme.selected : CodexTheme.input, in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).stroke(CodexTheme.border) }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var policySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            CodexSectionLabel(text: "执行策略")
            HStack(spacing: 8) {
                Text("超时")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
                TextField("秒", value: intBinding(WorkflowNodePolicy.timeoutSeconds), format: .number)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5))
                    .frame(width: 58)
                    .padding(6)
                    .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 5))
                Text("秒")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
                Text("重试")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
                Picker("重试", selection: intBinding(WorkflowNodePolicy.retryCount)) {
                    ForEach(0...WorkflowNodePolicy.maxRetryCount, id: \.self) { count in
                        Text("\(count) 次").tag(count)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 68)
            }
            Picker("失败后", selection: stringBinding(WorkflowNodePolicy.failurePolicy)) {
                Text("继续无依赖的后续节点").tag(WorkflowNodePolicy.failureContinue)
                Text("停止后续调度").tag(WorkflowNodePolicy.failureStop)
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .font(.system(size: 10))
            Text("缓存键包含参数与上游输入；修改后重跑不会复用旧结果。")
                .font(.system(size: 9))
                .foregroundStyle(CodexTheme.tertiary)
        }
        .padding(.top, 4)
    }

    private func isPolicyParameter(_ key: String) -> Bool {
        [WorkflowNodePolicy.timeoutSeconds, WorkflowNodePolicy.retryCount, WorkflowNodePolicy.failurePolicy].contains(key)
    }

    private func inspectorField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
            content()
        }
    }

    private func displayName(_ key: String) -> String {
        switch key {
        case "instruction": "任务指令"
        case "max_pages": "最多读取页数"
        case "title": "产物标题"
        case "operator": "条件运算"
        case "expected": "比较值"
        case "model_profile_id": "模型配置 ID"
        case "dataset_id": "指定数据集 UUID（可选）"
        case "paper_ids": "指定论文 ID（可选）"
        default: key
        }
    }

    private func stringBinding(_ key: String) -> Binding<String> {
        Binding(
            get: { node.parameters[key]?.stringValue ?? "" },
            set: { node.parameters[key] = .string($0) }
        )
    }

    private func intBinding(_ key: String) -> Binding<Int> {
        Binding(
            get: { node.parameters[key]?.intValue ?? 0 },
            set: { node.parameters[key] = .int($0) }
        )
    }

    private func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { node.parameters[key]?.boolValue ?? false },
            set: { node.parameters[key] = .bool($0) }
        )
    }
}

private struct WorkflowNodeLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (WorkflowNodeDefinition) -> Void

    private var grouped: [(String, [WorkflowNodeDefinition])] {
        let groups = Dictionary(grouping: WorkflowNodeRegistry.shared.definitions, by: \.category)
        return groups.keys.sorted().map { ($0, groups[$0]!) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("添加节点").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.plain).foregroundStyle(CodexTheme.secondary)
            }
            .padding(16)
            Divider().overlay(CodexTheme.border)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(grouped, id: \.0) { category, definitions in
                        VStack(alignment: .leading, spacing: 7) {
                            CodexSectionLabel(text: category)
                            ForEach(definitions, id: \.kind) { definition in
                                Button { onSelect(definition) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: definition.symbol)
                                            .frame(width: 22)
                                            .foregroundStyle(definition.isAvailable ? CodexTheme.secondary : CodexTheme.tertiary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(definition.title)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(definition.isAvailable ? CodexTheme.text : CodexTheme.tertiary)
                                            if let note = definition.availabilityNote {
                                                Text(note).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary).lineLimit(2)
                                            }
                                        }
                                        Spacer()
                                        if !definition.isAvailable {
                                            Text("第二阶段").font(.system(size: 8.5)).foregroundStyle(CodexTheme.orange)
                                        } else {
                                            Image(systemName: "plus").font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                                        }
                                    }
                                    .padding(9)
                                    .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                                .disabled(!definition.isAvailable)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 480, height: 580)
        .background(CodexTheme.background)
    }
}
