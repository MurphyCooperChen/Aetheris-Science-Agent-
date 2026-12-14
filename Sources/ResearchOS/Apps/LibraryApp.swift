import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct LibraryApp: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows
    @State private var selection: UUID?
    @State private var searchText = ""
    @State private var statusFilter: ReadingStatus?
    @State private var showingImportError = false
    @State private var showingManualEntry = false
    @State private var showingDeleteConfirmation = false

    private var filteredPapers: [Paper] {
        store.papers.filter { paper in
            let matchesSearch = searchText.isEmpty ||
                paper.title.localizedCaseInsensitiveContains(searchText) ||
                paper.authors.localizedCaseInsensitiveContains(searchText) ||
                paper.doi.localizedCaseInsensitiveContains(searchText) ||
                paper.tags.joined().localizedCaseInsensitiveContains(searchText)
            let matchesStatus = statusFilter == nil || paper.status == statusFilter
            return matchesSearch && matchesStatus
        }
    }

    private var selectedPaper: Paper? {
        guard let selection else { return nil }
        return store.papers.first { $0.id == selection }
    }

    var body: some View {
        NavigationSplitView {
            librarySidebar
        } detail: {
            detailContent
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: "标题、作者、DOI 或标签")
        .onAppear {
            if let focused = windows.focusPaperID {
                selection = focused
                windows.focusPaperID = nil
            } else if selection == nil {
                selection = store.papers.first?.id
            }
        }
        .onChange(of: windows.focusPaperID) { _, newValue in
            if let newValue {
                selection = newValue
                windows.focusPaperID = nil
            }
        }
        .onChange(of: store.papers) { _, papers in
            if let selection, !papers.contains(where: { $0.id == selection }) {
                self.selection = papers.first?.id
            }
        }
        .alert("导入失败", isPresented: $showingImportError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.lastError ?? "无法导入所选文件。")
        }
        .sheet(isPresented: $showingManualEntry) {
            ManualPaperSheet { id in selection = id }
        }
        .confirmationDialog(
            "删除这篇文献？",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除文献与 PDF", role: .destructive) {
                guard let selection else { return }
                do {
                    try store.deletePaper(id: selection)
                } catch {
                    store.report(error)
                    showingImportError = true
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("阅读笔记、题录和已导入的 PDF 副本将被永久删除。")
        }
    }

    private var detailContent: some View {
        if let paper = selectedPaper {
            return AnyView(paperDetail(paper))
        }
        return AnyView(ResearchEmptyState(
            symbol: "books.vertical",
            title: "建立你的研究书库",
            message: "导入 PDF，记录题录、标签和阅读笔记，并把文献关联到研究项目。",
            actionTitle: "导入 PDF",
            action: { importPDFs() }
        ))
    }

    private var librarySidebar: some View {
        List(selection: $selection) {
                Section("阅读状态") {
                    Button {
                        statusFilter = nil
                    } label: {
                        SidebarRow(title: "全部文献", symbol: "books.vertical", count: store.papers.count, isSelected: statusFilter == nil)
                    }
                    .buttonStyle(.plain)
                    ForEach(ReadingStatus.allCases) { status in
                        Button {
                            statusFilter = status
                        } label: {
                            SidebarRow(
                                title: status.rawValue,
                                symbol: status.symbol,
                                count: store.papers.filter { $0.status == status }.count,
                                isSelected: statusFilter == status
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("书库") {
                    ForEach(filteredPapers) { paper in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(paper.title)
                                .font(.callout.weight(.medium))
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                Image(systemName: paper.status.symbol)
                                if !paper.year.isEmpty { Text(paper.year) }
                                if paper.fileName != nil {
                                    Image(systemName: "paperclip")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .tag(paper.id)
                        .contextMenu {
                            Button("删除文献与附件", role: .destructive) {
                                selection = paper.id
                                showingDeleteConfirmation = true
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button {
                        importPDFs()
                    } label: {
                        Label("导入 PDF", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        showingManualEntry = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("手动添加题录")
                }
                .padding(12)
            }
    }

    private func paperDetail(_ paper: Paper) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("文献标题", text: binding(for: paper).title, axis: .vertical)
                        .font(.title2.weight(.semibold))
                        .textFieldStyle(.plain)
                    TextField("作者", text: binding(for: paper).authors)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("阅读状态", selection: binding(for: paper).status) {
                    ForEach(ReadingStatus.allCases) { status in
                        Label(status.rawValue, systemImage: status.symbol).tag(status)
                    }
                }
                .fixedSize()
                Menu {
                    if let url = store.paperFileURL(paper) {
                        Button("在访达中显示 PDF") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("删除文献与附件", role: .destructive) {
                        showingDeleteConfirmation = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(16)

            Divider()

            GeometryReader { geometry in
                HSplitView {
                    Group {
                        if let url = store.paperFileURL(paper) {
                            PDFViewRepresentable(url: url)
                                .background(Color(nsColor: .underPageBackgroundColor))
                        } else {
                            VStack(spacing: 16) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 44, weight: .light))
                                    .foregroundStyle(.secondary)
                                Text("这条题录还没有 PDF 附件")
                                    .foregroundStyle(.secondary)
                                Button("导入 PDF") { importPDFs(for: paper.id) }
                                    .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.25))
                        }
                    }
                    .frame(minWidth: 360)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            metadata(paper)
                            Divider()
                            VStack(alignment: .leading, spacing: 10) {
                                Text("阅读笔记")
                                    .font(.headline)
                                TextEditor(text: binding(for: paper).notes)
                                    .font(.callout)
                                    .lineSpacing(5)
                                    .scrollContentBackground(.hidden)
                                    .frame(minHeight: 240)
                                    .padding(8)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        .padding(16)
                    }
                    .frame(width: max(260, min(340, geometry.size.width * 0.32)))
                }
            }
        }
    }

    private func metadata(_ paper: Paper) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("题录")
                .font(.headline)
            LabeledContent("年份") {
                TextField("年份", text: binding(for: paper).year)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("期刊 / 会议") {
                TextField("来源", text: binding(for: paper).venue)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("DOI") {
                TextField("DOI", text: binding(for: paper).doi)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("项目") {
                Picker("项目", selection: projectBinding(for: paper)) {
                    Text("未关联").tag(UUID?.none)
                    ForEach(store.projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
                .labelsHidden()
                .frame(width: 170)
            }
            LabeledContent("标签") {
                TextField("逗号分隔", text: tagsBinding(for: paper))
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.caption)
    }

    private func importPDFs(for paperID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = paperID == nil
        panel.canChooseDirectories = false
        panel.message = "选择要复制到 Aetheris 工作区书库的 PDF"
        guard panel.runModal() == .OK else { return }

        for url in panel.urls {
            do {
                if let paperID {
                    try store.reimportPaperPDF(id: paperID, from: url)
                } else {
                    let paper = try store.importPaper(from: url, projectID: nil)
                    selection = paper.id
                }
            } catch {
                store.report(error)
                showingImportError = true
            }
        }
    }

    private func binding(for paper: Paper) -> Binding<Paper> {
        Binding {
            store.papers.first { $0.id == paper.id } ?? paper
        } set: { updated in
            guard let index = store.papers.firstIndex(where: { $0.id == paper.id }) else { return }
            store.papers[index] = updated
            store.save()
        }
    }

    private func projectBinding(for paper: Paper) -> Binding<UUID?> {
        Binding {
            store.papers.first { $0.id == paper.id }?.projectID
        } set: { projectID in
            guard let index = store.papers.firstIndex(where: { $0.id == paper.id }) else { return }
            store.papers[index].projectID = projectID
            store.save()
        }
    }

    private func tagsBinding(for paper: Paper) -> Binding<String> {
        Binding {
            store.papers.first { $0.id == paper.id }?.tags.joined(separator: ", ") ?? ""
        } set: { value in
            guard let index = store.papers.firstIndex(where: { $0.id == paper.id }) else { return }
            store.papers[index].tags = value
                .components(separatedBy: CharacterSet(charactersIn: ",，"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            store.save()
        }
    }
}

private struct PDFViewRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .underPageBackgroundColor
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
            nsView.autoScales = true
        }
    }
}

private struct ManualPaperSheet: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var authors = ""
    @State private var year = ""
    @State private var doi = ""
    let onCreate: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("手动添加题录")
                .font(.title2.weight(.semibold))
            Form {
                TextField("标题", text: $title, axis: .vertical)
                    .lineLimit(2...4)
                TextField("作者", text: $authors)
                TextField("年份", text: $year)
                TextField("DOI", text: $doi)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    let paper = Paper(
                        title: title,
                        authors: authors,
                        year: year,
                        venue: "",
                        doi: doi,
                        tags: [],
                        status: .unread,
                        notes: ""
                    )
                    store.papers.insert(paper, at: 0)
                    store.save()
                    onCreate(paper.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
