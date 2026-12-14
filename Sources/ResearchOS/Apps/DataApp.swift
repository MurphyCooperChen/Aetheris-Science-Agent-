import SwiftUI
import UniformTypeIdentifiers
import Charts

struct DataApp: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows
    @State private var selection: UUID?
    @State private var searchText = ""
    @State private var table: DataTable?
    @State private var selectedNumericColumn: Int?
    @State private var showingImportError = false
    @State private var showingDeleteConfirmation = false

    private var selectedDataset: ResearchDataset? {
        guard let selection else { return nil }
        return store.datasets.first { $0.id == selection }
    }

    private var filteredDatasets: [ResearchDataset] {
        if searchText.isEmpty { return store.datasets }
        return store.datasets.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.headers.joined().localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("数据集") {
                    ForEach(filteredDatasets) { dataset in
                        VStack(alignment: .leading, spacing: 5) {
                            Label(dataset.name, systemImage: "tablecells.fill")
                                .lineLimit(1)
                            Text("\(dataset.rowCount) 行 · \(dataset.headers.count) 列")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(dataset.id)
                        .contextMenu {
                            Button("删除数据集", role: .destructive) {
                                selection = dataset.id
                                showingDeleteConfirmation = true
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
            .safeAreaInset(edge: .bottom) {
                Button(action: importCSV) {
                    Label("导入 CSV / TSV", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(12)
            }
        } detail: {
            if let dataset = selectedDataset {
                datasetDetail(dataset)
            } else {
                ResearchEmptyState(
                    symbol: "tablecells",
                    title: "从原始数据开始",
                    message: "导入 CSV 或 TSV，检查字段与缺失值，并查看数值列的描述统计。文件会复制到本地工作区。",
                    actionTitle: "导入数据",
                    action: importCSV
                )
            }
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: "搜索数据集或字段")
        .onAppear {
            if let focused = windows.focusDatasetID {
                selection = focused
                windows.focusDatasetID = nil
            } else if selection == nil {
                selection = store.datasets.first?.id
            }
            loadTable()
        }
        .onChange(of: selection) { _, _ in loadTable() }
        .onChange(of: windows.focusDatasetID) { _, newValue in
            if let newValue {
                selection = newValue
                windows.focusDatasetID = nil
            }
        }
        .alert("数据导入失败", isPresented: $showingImportError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.lastError ?? "无法读取所选数据文件。")
        }
        .confirmationDialog(
            "删除这个数据集？",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除数据集与本地副本", role: .destructive) {
                guard let selection else { return }
                do {
                    try store.deleteDataset(id: selection)
                } catch {
                    store.report(error)
                    showingImportError = true
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已导入的数据文件及其预览将被删除，原始位置的文件不受影响。")
        }
    }

    private func datasetDetail(_ dataset: ResearchDataset) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(dataset.name)
                        .font(.title2.weight(.semibold))
                    Text("导入于 \(dataset.addedAt, format: .dateTime.year().month().day()) · \(dataset.rowCount) 行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("关联项目", selection: projectBinding(for: dataset)) {
                    Text("未关联项目").tag(UUID?.none)
                    ForEach(store.projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
                .frame(width: 200)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([store.datasetFileURL(dataset)])
                } label: {
                    Image(systemName: "folder")
                }
                .help("在访达中显示原始副本")
                Menu {
                    Button("删除数据集", role: .destructive) {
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

            if let table {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        statistics(table)
                        dataTable(table)
                    }
                    .padding(16)
                }
            } else {
                ProgressView("正在读取数据…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.25))
    }

    @ViewBuilder
    private func statistics(_ table: DataTable) -> some View {
        let summaries = table.numericColumns
        if !summaries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: "数值概览", detail: "仅统计可解析为数字的单元格")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(summaries) { summary in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(summary.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text("均值 \(format(summary.mean))")
                                    .font(.callout.weight(.medium))
                                Text("范围 \(format(summary.minimum)) – \(format(summary.maximum)) · n=\(summary.count)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .frame(width: 190, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }

                if let column = selectedNumericColumn ?? summaries.first?.id,
                   let summary = summaries.first(where: { $0.id == column }) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("列趋势 · \(summary.name)")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Picker("数值列", selection: Binding(
                                get: { column },
                                set: { selectedNumericColumn = $0 }
                            )) {
                                ForEach(summaries) { item in
                                    Text(item.name).tag(item.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 160)
                        }
                        Chart(Array(table.rows.prefix(300).enumerated()), id: \.offset) { index, row in
                            if column < row.count, let value = Double(row[column]) {
                                LineMark(
                                    x: .value("行", index + 1),
                                    y: .value(summary.name, value)
                                )
                                .foregroundStyle(AppID.data.tint)
                                .interpolationMethod(.monotone)
                            }
                        }
                        .chartXAxisLabel("前 300 行")
                        .frame(height: 170)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        } else {
            Text("未检测到数值列；表格仍可用于字段检查。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func dataTable(_ table: DataTable) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "数据预览", detail: "最多显示前 500 行，可横向滚动")
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(table.rows.prefix(500).enumerated()), id: \.offset) { index, row in
                            HStack(spacing: 0) {
                                Text("\(index + 2)")
                                    .frame(width: 44, alignment: .trailing)
                                    .foregroundStyle(.tertiary)
                                ForEach(Array(table.headers.enumerated()), id: \.offset) { column, _ in
                                    Text(column < row.count ? row[column] : "")
                                        .lineLimit(1)
                                        .frame(width: 150, alignment: .leading)
                                        .padding(.leading, 10)
                                }
                            }
                            .font(.caption)
                            .padding(.vertical, 6)
                            .background(index.isMultiple(of: 2) ? Color.white.opacity(0.025) : Color.clear)
                        }
                    } header: {
                        HStack(spacing: 0) {
                            Text("#")
                                .frame(width: 44, alignment: .trailing)
                            ForEach(Array(table.headers.enumerated()), id: \.offset) { _, header in
                                Text(header)
                                    .lineLimit(1)
                                    .frame(width: 150, alignment: .leading)
                                    .padding(.leading, 10)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 9)
                        .background(.bar)
                    }
                }
                .frame(minWidth: 44 + CGFloat(table.headers.count) * 150, alignment: .leading)
            }
            .frame(minHeight: 300)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func loadTable() {
        guard let dataset = selectedDataset else {
            table = nil
            return
        }
        do {
            table = try store.fullTable(for: dataset)
            selectedNumericColumn = table?.numericColumns.first?.id
        } catch {
            store.report(error)
            table = nil
            showingImportError = true
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "选择 CSV 或 TSV 数据文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let dataset = try store.importDataset(from: url, projectID: nil)
            selection = dataset.id
            loadTable()
        } catch {
            store.report(error)
            showingImportError = true
        }
    }

    private func projectBinding(for dataset: ResearchDataset) -> Binding<UUID?> {
        Binding {
            store.datasets.first { $0.id == dataset.id }?.projectID
        } set: { projectID in
            guard let index = store.datasets.firstIndex(where: { $0.id == dataset.id }) else { return }
            store.datasets[index].projectID = projectID
            store.save()
        }
    }

    private func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...3)))
    }
}
