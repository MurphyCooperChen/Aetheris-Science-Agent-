import SwiftUI
import AppKit
import UniformTypeIdentifiers

private enum FinderSection: String, CaseIterable, Identifiable {
    case recents = "最近使用"
    case projects = "项目"
    case papers = "文献"
    case datasets = "数据"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .recents: "clock"
        case .projects: "folder"
        case .papers: "doc.text"
        case .datasets: "tablecells"
        }
    }
}

private enum FinderViewMode: String, CaseIterable, Identifiable {
    case icons
    case list
    case columns
    case gallery

    var id: String { rawValue }
    var title: String {
        switch self {
        case .icons: "图标"
        case .list: "列表"
        case .columns: "分栏"
        case .gallery: "画廊"
        }
    }
    var symbol: String {
        switch self {
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        case .gallery: "photo.on.rectangle"
        }
    }
}

enum FinderItemCategory {
    case project
    case paper
    case dataset
}

struct FinderMetadataField: Identifiable {
    let label: String
    let value: String

    var id: String { label }
}

struct FinderItem: Identifiable {
    let id: UUID
    let name: String
    let kind: String
    let location: String
    let date: Date
    let dateLabel: String
    let symbol: String
    let tint: Color
    let category: FinderItemCategory
    let fileURL: URL?
    let metadata: [FinderMetadataField]
    let open: (WindowManager) -> Void

    init(
        id: UUID,
        name: String,
        kind: String,
        location: String,
        date: Date,
        dateLabel: String,
        symbol: String,
        tint: Color,
        category: FinderItemCategory,
        fileURL: URL?,
        details: [FinderMetadataField] = [],
        open: @escaping (WindowManager) -> Void
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.location = location
        self.date = date
        self.dateLabel = dateLabel
        self.symbol = symbol
        self.tint = tint
        self.category = category
        self.fileURL = fileURL
        self.open = open

        var fields = [
            FinderMetadataField(label: "种类", value: kind),
            FinderMetadataField(label: "位置", value: location),
            FinderMetadataField(
                label: dateLabel,
                value: date.formatted(date: .abbreviated, time: .shortened)
            )
        ]
        if let fileURL,
           let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attributes[.size] as? NSNumber {
            fields.append(FinderMetadataField(
                label: "大小",
                value: ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
            ))
        }
        fields.append(contentsOf: details)
        metadata = fields
    }
}

struct FinderApp: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows

    @State private var section: FinderSection = .recents
    @State private var history: [FinderSection] = [.recents]
    @State private var historyIndex = 0
    @State private var viewMode: FinderViewMode = .icons
    @State private var searchText = ""
    @State private var selection: UUID?
    @State private var quickLookID: UUID?
    @FocusState private var isSearchFocused: Bool

    private var items: [FinderItem] {
        var result: [FinderItem] = []
        if section == .recents || section == .projects {
            result += store.projects.map(makeProjectItem)
        }
        if section == .recents || section == .papers {
            result += store.papers.map(makePaperItem)
        }
        if section == .recents || section == .datasets {
            result += store.datasets.map(makeDatasetItem)
        }
        result.sort { $0.date > $1.date }

        if !searchText.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(searchText) ||
                $0.location.localizedCaseInsensitiveContains(searchText) ||
                $0.kind.localizedCaseInsensitiveContains(searchText)
            }
        }
        return result
    }

    private var selectedItem: FinderItem? {
        guard let selection else { return nil }
        return items.first { $0.id == selection }
    }

    private var quickLookItem: FinderItem? {
        guard let quickLookID else { return nil }
        return items.first { $0.id == quickLookID }
    }

    private var sectionBinding: Binding<FinderSection> {
        Binding(
            get: { section },
            set: { navigate(to: $0) }
        )
    }

    var body: some View {
        ZStack {
            NavigationSplitView {
                sidebar
            } detail: {
                detail
            }

            if let item = quickLookItem {
                FinderQuickLookOverlay(
                    item: item,
                    onClose: { quickLookID = nil },
                    onOpen: { open(item) }
                )
                .transition(.opacity)
                .zIndex(20)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: quickLookID)
        .onAppear {
            validateSelection()
            if let mode = ProcessInfo.processInfo.environment["RESEARCHOS_FINDER_MODE"] {
                switch mode {
                case "list": viewMode = .list
                case "columns": viewMode = .columns
                case "gallery": viewMode = .gallery
                default: viewMode = .icons
                }
                selection = items.first?.id
            }
        }
        .onChange(of: searchText) { _, _ in validateSelection() }
        .onChange(of: viewMode) { _, _ in validateSelection() }
        .onChange(of: items.map(\.id)) { _, _ in validateSelection() }
        .onKeyPress(.space) {
            guard quickLookID == nil, !isSearchFocused, let selectedItem else { return .ignored }
            showQuickLook(selectedItem)
            return .handled
        }
    }

    private var sidebar: some View {
        List(selection: sectionBinding) {
            Section("个人收藏") {
                ForEach(FinderSection.allCases) { item in
                    Label(item.rawValue, systemImage: item.symbol)
                        .tag(item)
                }
            }
            Section("位置") {
                Button {
                    store.revealDataDirectory()
                } label: {
                    Label("Aetheris 工作区", systemImage: "externaldrive")
                }
                .buttonStyle(.plain)
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
    }

    private var detail: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
            Divider()
            pathBar
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarRow(showsQuickLookTitle: true, searchWidth: 176)
            toolbarRow(showsQuickLookTitle: false, searchWidth: 120)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(.bar)
    }

    private func toolbarRow(showsQuickLookTitle: Bool, searchWidth: CGFloat) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Button(action: goBack) {
                    Image(systemName: "chevron.left")
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.borderless)
                .disabled(historyIndex == 0)
                .help("后退")

                Button(action: goForward) {
                    Image(systemName: "chevron.right")
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.borderless)
                .disabled(historyIndex >= history.count - 1)
                .help("前进")
            }

            Picker("显示模式", selection: $viewMode) {
                ForEach(FinderViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol)
                        .labelStyle(.iconOnly)
                        .help(mode.title)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .frame(width: 156)
            .help("显示模式")

            Button {
                if let selectedItem { showQuickLook(selectedItem) }
            } label: {
                if showsQuickLookTitle {
                    Label("快速查看", systemImage: "eye")
                } else {
                    Image(systemName: "eye")
                        .frame(width: 20)
                }
            }
            .buttonStyle(.borderless)
            .disabled(selectedItem == nil)
            .help("快速查看（空格）")

            Menu {
                Button("打开") {
                    if let selectedItem { open(selectedItem) }
                }
                .disabled(selectedItem == nil)

                Button("快速查看") {
                    if let selectedItem { showQuickLook(selectedItem) }
                }
                .disabled(selectedItem == nil)

                if let selectedItem, let fileURL = selectedItem.fileURL {
                    Button("在数据目录中显示") {
                        reveal(fileURL)
                    }
                }

                Divider()

                Button("打开数据目录") {
                    store.revealDataDirectory()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 20, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28)
            .help("操作")

            Spacer(minLength: 4)

            if showsQuickLookTitle {
                searchField
                    .frame(width: searchWidth)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("搜索", text: $searchText)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($isSearchFocused)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
        .help("搜索名称、位置或种类")
    }

    @ViewBuilder
    private var content: some View {
        if items.isEmpty {
            ResearchEmptyState(
                symbol: section.symbol,
                title: searchText.isEmpty ? "没有项目" : "没有匹配结果",
                message: searchText.isEmpty
                    ? "可在科研项目、文献库或数据台中创建和导入内容。"
                    : "尝试其他名称、位置或种类。"
            )
        } else {
            switch viewMode {
            case .icons:
                FinderIconBrowser(
                    items: items,
                    selection: $selection,
                    open: open,
                    quickLook: showQuickLook
                )
            case .list:
                FinderTableBrowser(
                    items: items,
                    selection: $selection,
                    open: open,
                    quickLook: showQuickLook
                )
            case .columns:
                FinderColumnBrowser(
                    items: items,
                    selection: $selection,
                    open: open,
                    quickLook: showQuickLook
                )
            case .gallery:
                FinderGalleryBrowser(
                    items: items,
                    selection: $selection,
                    open: open,
                    quickLook: showQuickLook
                )
            }
        }
    }

    private var pathBar: some View {
        HStack(spacing: 6) {
            Button {
                store.revealDataDirectory()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                    Text("Aetheris 工作区")
                }
            }
            .buttonStyle(.plain)

            Text("›")
                .foregroundStyle(.tertiary)
            Text(section.rawValue)

            if !searchText.isEmpty {
                Text("›")
                    .foregroundStyle(.tertiary)
                Text("搜索结果")
            }

            Spacer(minLength: 8)

            if selection != nil {
                Text("已选择 1 项，共 \(items.count) 项")
            } else {
                Text("\(items.count) 个项目")
            }

            Button {
                store.revealDataDirectory()
            } label: {
                Image(systemName: "folder")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("在访达中打开本地数据目录")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
    }

    private func makeProjectItem(_ project: ResearchProject) -> FinderItem {
        let location = project.field.isEmpty ? "项目" : project.field
        var details: [FinderMetadataField] = [
            FinderMetadataField(label: "项目状态", value: project.status.rawValue)
        ]
        if !project.tasks.isEmpty {
            let done = project.tasks.filter(\.isDone).count
            details.append(FinderMetadataField(
                label: "任务",
                value: "\(done) / \(project.tasks.count) 已完成"
            ))
        }
        if !project.summary.isEmpty {
            details.append(FinderMetadataField(label: "摘要", value: project.summary))
        }

        return FinderItem(
            id: project.id,
            name: project.name,
            kind: "研究项目",
            location: location,
            date: project.updatedAt,
            dateLabel: "修改日期",
            symbol: "folder.fill",
            tint: AppID.projects.tint,
            category: .project,
            fileURL: nil,
            details: details
        ) { $0.openProject(id: project.id) }
    }

    private func makePaperItem(_ paper: Paper) -> FinderItem {
        let fileURL = existingFileURL(store.paperFileURL(paper))
        let location = paper.projectID.flatMap { id in
            store.projects.first { $0.id == id }?.name
        } ?? "未关联项目"

        var details: [FinderMetadataField] = [
            FinderMetadataField(label: "阅读状态", value: paper.status.rawValue)
        ]
        if !paper.authors.isEmpty {
            details.append(FinderMetadataField(label: "作者", value: paper.authors))
        }
        if !paper.year.isEmpty {
            details.append(FinderMetadataField(label: "年份", value: paper.year))
        }
        if !paper.venue.isEmpty {
            details.append(FinderMetadataField(label: "来源", value: paper.venue))
        }
        if let fileName = paper.fileName, fileURL == nil {
            details.append(FinderMetadataField(label: "附件状态", value: "本地文件缺失：\(fileName)"))
        }

        return FinderItem(
            id: paper.id,
            name: paper.title,
            kind: fileURL == nil ? "题录" : "PDF 文稿",
            location: location,
            date: paper.addedAt,
            dateLabel: "添加日期",
            symbol: paper.fileName == nil ? "doc.text" : "doc.richtext.fill",
            tint: AppID.library.tint,
            category: .paper,
            fileURL: fileURL,
            details: details
        ) { $0.openPaper(id: paper.id) }
    }

    private func makeDatasetItem(_ dataset: ResearchDataset) -> FinderItem {
        let fileURL = existingFileURL(store.datasetFileURL(dataset))
        let location = dataset.projectID.flatMap { id in
            store.projects.first { $0.id == id }?.name
        } ?? "未关联项目"
        let ext = URL(fileURLWithPath: dataset.fileName).pathExtension.lowercased()
        let kind: String
        switch ext {
        case "csv": kind = "CSV 表格"
        case "tsv": kind = "TSV 表格"
        default: kind = "表格数据"
        }

        let details = [
            FinderMetadataField(label: "数据行", value: "\(dataset.rowCount) 行"),
            FinderMetadataField(label: "字段数", value: "\(dataset.headers.count) 列")
        ]

        return FinderItem(
            id: dataset.id,
            name: dataset.name,
            kind: kind,
            location: location,
            date: dataset.addedAt,
            dateLabel: "添加日期",
            symbol: "tablecells.fill",
            tint: AppID.data.tint,
            category: .dataset,
            fileURL: fileURL,
            details: details
        ) { $0.openDataset(id: dataset.id) }
    }

    private func existingFileURL(_ url: URL?) -> URL? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func navigate(to newSection: FinderSection) {
        guard section != newSection else { return }
        if historyIndex < history.count - 1 {
            history.removeLast(history.count - historyIndex - 1)
        }
        history.append(newSection)
        historyIndex = history.count - 1
        section = newSection
        selection = nil
        quickLookID = nil
    }

    private func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        section = history[historyIndex]
        selection = nil
        quickLookID = nil
    }

    private func goForward() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        section = history[historyIndex]
        selection = nil
        quickLookID = nil
    }

    private func validateSelection() {
        let ids = Set(items.map(\.id))
        if let selection, !ids.contains(selection) {
            self.selection = nil
        }
        if viewMode == .gallery, selection == nil {
            selection = items.first?.id
        }
        if let quickLookID, !ids.contains(quickLookID) {
            self.quickLookID = nil
        }
    }

    private func showQuickLook(_ item: FinderItem) {
        selection = item.id
        quickLookID = item.id
    }

    private func open(_ item: FinderItem) {
        quickLookID = nil
        item.open(windows)
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

struct FinderItemIcon: View {
    let item: FinderItem
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let url = item.fileURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .scaledToFit()
            } else if item.category == .project {
                Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: size * 0.68, weight: .regular))
                    .foregroundStyle(item.tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct FinderItemInteractions: ViewModifier {
    let item: FinderItem
    let open: () -> Void
    let quickLook: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
            .contextMenu {
                Button("打开", action: open)
                Button("快速查看", action: quickLook)
                if let fileURL = item.fileURL {
                    Button("在数据目录中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    }
                }
            }
    }
}

private extension View {
    func finderItemInteractions(
        _ item: FinderItem,
        open: @escaping () -> Void,
        quickLook: @escaping () -> Void
    ) -> some View {
        modifier(FinderItemInteractions(item: item, open: open, quickLook: quickLook))
    }
}

private struct FinderIconBrowser: View {
    let items: [FinderItem]
    @Binding var selection: UUID?
    let open: (FinderItem) -> Void
    let quickLook: (FinderItem) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 104, maximum: 128), spacing: 16)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    FinderIconTile(item: item, isSelected: selection == item.id)
                        .onTapGesture { selection = item.id }
                        .finderItemInteractions(
                            item,
                            open: { open(item) },
                            quickLook: { quickLook(item) }
                        )
                }
            }
            .padding(20)
        }
    }
}

private struct FinderIconTile: View {
    let item: FinderItem
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 8) {
            FinderItemIcon(item: item, size: 56)
            Text(item.name)
                .font(.callout)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 104, height: 34)
                .padding(.horizontal, 4)
                .background(
                    isSelected ? Color.accentColor : .clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .frame(width: 112, height: 104)
        .help(item.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FinderTableBrowser: View {
    let items: [FinderItem]
    @Binding var selection: UUID?
    let open: (FinderItem) -> Void
    let quickLook: (FinderItem) -> Void

    var body: some View {
        Table(items, selection: $selection) {
            TableColumn("名称") { item in
                cell(item) {
                    HStack(spacing: 8) {
                        FinderItemIcon(item: item, size: 20)
                        Text(item.name)
                            .lineLimit(1)
                    }
                }
            }
            .width(min: 170, ideal: 250)

            TableColumn("位置") { item in
                cell(item) {
                    Text(item.location)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 100, ideal: 150)

            TableColumn("种类") { item in
                cell(item) {
                    Text(item.kind)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 84, ideal: 104)

            TableColumn("日期") { item in
                cell(item) {
                    Text(item.date, format: .dateTime.year().month().day())
                        .foregroundStyle(.secondary)
                }
            }
            .width(96)
        }
        .tableStyle(.inset)
    }

    private func cell<Content: View>(
        _ item: FinderItem,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .finderItemInteractions(
                item,
                open: { open(item) },
                quickLook: { quickLook(item) }
            )
    }
}

private struct FinderColumnBrowser: View {
    let items: [FinderItem]
    @Binding var selection: UUID?
    let open: (FinderItem) -> Void
    let quickLook: (FinderItem) -> Void

    private var selectedItem: FinderItem? {
        guard let selection else { return nil }
        return items.first { $0.id == selection }
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(items) { item in
                        HStack(spacing: 8) {
                            FinderItemIcon(item: item, size: 20)
                            Text(item.name)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                        .tag(item.id)
                        .finderItemInteractions(
                            item,
                            open: { open(item) },
                            quickLook: { quickLook(item) }
                        )
                    }
                }
                .listStyle(.inset)
                .frame(width: proxy.size.width < 560 ? 150 : 190)

                Divider()

                FinderPreviewPane(item: selectedItem, quickLook: quickLook)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                FinderMetadataView(item: selectedItem)
                    .frame(width: proxy.size.width < 560 ? 160 : 190)
            }
        }
    }
}

private struct FinderPreviewPane: View {
    let item: FinderItem?
    let quickLook: (FinderItem) -> Void

    var body: some View {
        if let item {
            VStack(spacing: 16) {
                Spacer(minLength: 0)
                FinderItemIcon(item: item, size: 96)
                Text(item.name)
                    .font(.headline)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
                Text(item.kind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("快速查看") {
                    quickLook(item)
                }
                .buttonStyle(.bordered)
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("选择一项以预览")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct FinderMetadataView: View {
    let item: FinderItem?

    var body: some View {
        ScrollView {
            if let item {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        FinderItemIcon(item: item, size: 36)
                        Text(item.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(3)
                    }

                    Divider()

                    ForEach(item.metadata) { field in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(field.label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(field.value)
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(16)
            } else {
                Text("未选择项目")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(16)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }
}

private struct FinderGalleryBrowser: View {
    let items: [FinderItem]
    @Binding var selection: UUID?
    let open: (FinderItem) -> Void
    let quickLook: (FinderItem) -> Void

    private var currentItem: FinderItem? {
        if let selection, let item = items.first(where: { $0.id == selection }) {
            return item
        }
        return items.first
    }

    private var currentIndex: Int? {
        guard let currentItem else { return nil }
        return items.firstIndex { $0.id == currentItem.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                galleryStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                FinderMetadataView(item: currentItem)
                    .frame(width: 190)
            }

            Divider()
            filmstrip
                .frame(height: 82)
                .clipped()
        }
    }

    private var galleryStage: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)

            HStack(spacing: 20) {
                Button {
                    step(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.title3)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .disabled(currentIndex == 0)
                .help("上一项")

                if let currentItem {
                    FinderItemIcon(item: currentItem, size: 128)
                } else {
                    Image(systemName: "doc")
                        .font(.system(size: 72, weight: .light))
                        .foregroundStyle(.secondary)
                }

                Button {
                    step(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.title3)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .disabled(currentIndex == nil || currentIndex == items.count - 1)
                .help("下一项")
            }

            if let currentItem {
                Text(currentItem.name)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                Text(currentItem.kind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let currentIndex {
                Text("\(currentIndex + 1) / \(items.count)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private var filmstrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(items) { item in
                    Button {
                        selection = item.id
                    } label: {
                        VStack(spacing: 4) {
                            FinderItemIcon(item: item, size: 40)
                            Text(item.name)
                                .font(.caption2)
                                .lineLimit(1)
                                .frame(width: 76)
                        }
                        .padding(6)
                        .background(
                            currentItem?.id == item.id ? Color.accentColor.opacity(0.14) : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .finderItemInteractions(
                        item,
                        open: { open(item) },
                        quickLook: { quickLook(item) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func step(by delta: Int) {
        guard let currentIndex else { return }
        let next = currentIndex + delta
        guard items.indices.contains(next) else { return }
        selection = items[next].id
    }
}
